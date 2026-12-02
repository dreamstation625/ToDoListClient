/**
 * 界面截图。
 *
 * 用 CDP 直连本机 Chrome，不依赖 Playwright：只做「打开页面、等稳定、
 * 截图」三件事，不需要额外安装。
 *
 * 用途说明：Flutter 的最终交付目标是 Android 与 Windows，这里的 Web
 * 截图只用来检查**视觉与排版**。平台能力（安全存储、系统通知、日历写入）
 * 在 Web 上跑不通，不能当作交付验收。
 *
 * 用法：node tool/shot.mjs <url> <输出目录> [--width 1440] [--theme dark]
 */
import { spawn } from 'node:child_process'
import { mkdir, writeFile, rm } from 'node:fs/promises'
import path from 'node:path'

const CHROME = 'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe'
const url = process.argv[2] ?? 'http://127.0.0.1:5273/'
const outDir = process.argv[3] ?? 'shots'
const args = process.argv.slice(4)
const argOf = (n, d) => {
  const i = args.indexOf(`--${n}`)
  return i >= 0 ? args[i + 1] : d
}

const width = Number(argOf('width', 1440))
const height = Number(argOf('height', 900))
const theme = argOf('theme', 'light')
const name = argOf('name', `${theme}-${width}`)
const waitMs = Number(argOf('wait', 3500))
/** 登录后要截的页面路径，逗号分隔。空表示只截当前 URL。 */
const routes = argOf('routes', '').split(',').filter(Boolean)
/** 注入的脚本（在页面加载后执行），用于填表、点击。 */
const script = argOf('script', '')
/** 登录凭据，格式 user:pass。给了就先自动登录。 */
const login = argOf('login', '')

const port = 9500 + Math.floor(Math.random() * 400)
const profile = path.join(process.cwd(), '.shots', `.chrome-${port}`)
await mkdir(outDir, { recursive: true })

const chrome = spawn(
  CHROME,
  [
    `--remote-debugging-port=${port}`,
    `--user-data-dir=${profile}`,
    '--headless=new',
    '--disable-gpu',
    '--hide-scrollbars',
    '--no-first-run',
    '--no-default-browser-check',
    '--no-sandbox',
    // headless 下没有 GPU，Flutter Web 默认走 WebGL 会画出空白画面。
    // 强制 SwiftShader 软件渲染，canvas 才有内容。
    '--use-gl=swiftshader',
    '--enable-unsafe-swiftshader',
    '--enable-webgl',
    '--ignore-gpu-blocklist',
    '--disable-software-rasterizer=false',
    `--window-size=${width},${height}`,
    'about:blank',
  ],
  { stdio: 'ignore' },
)

async function wsUrl() {
  for (let i = 0; i < 60; i++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()
      const p = list.find((t) => t.type === 'page')
      if (p?.webSocketDebuggerUrl) return p.webSocketDebuggerUrl
    } catch {
      /* 还没起 */
    }
    await new Promise((r) => setTimeout(r, 250))
  }
  throw new Error('CDP 连不上')
}

class Cdp {
  constructor(ws) {
    this.ws = ws
    this.i = 0
    this.p = new Map()
    ws.addEventListener('message', (e) => {
      const m = JSON.parse(e.data)
      if (m.id && this.p.has(m.id)) {
        const { res, rej } = this.p.get(m.id)
        this.p.delete(m.id)
        m.error ? rej(new Error(JSON.stringify(m.error))) : res(m.result)
      }
    })
  }

  send(method, params = {}) {
    const id = ++this.i
    const q = new Promise((res, rej) => this.p.set(id, { res, rej }))
    this.ws.send(JSON.stringify({ id, method, params }))
    return q
  }

  async eval(expression) {
    const r = await this.send('Runtime.evaluate', {
      expression,
      returnByValue: true,
      awaitPromise: true,
    })
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? 'eval 失败')
    return r.result.value
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

try {
  const url0 = await wsUrl()
  const ws = await new Promise((res, rej) => {
    const s = new WebSocket(url0)
    s.addEventListener('open', () => res(s))
    s.addEventListener('error', rej)
  })
  const cdp = new Cdp(ws)
  await cdp.send('Page.enable')
  await cdp.send('Runtime.enable')

  await cdp.send('Emulation.setDeviceMetricsOverride', {
    width,
    height,
    deviceScaleFactor: 2,
    mobile: width < 700,
  })

  // Flutter Web 是 canvas 渲染，没有 DOM 可选。所以要靠坐标点击，
  // 或者走「先注入 localStorage 再刷新」这种绕法。
  await cdp.send('Page.navigate', { url })
  await sleep(waitMs)

  // 主题在 shared_preferences 的 Web 实现里就是 localStorage，
  // key 前缀固定 flutter.，值是 JSON 编码的字符串。
  await cdp.eval(`localStorage.setItem('flutter.client.theme', JSON.stringify(${JSON.stringify(theme)}))`)

  if (login) {
    const [u, p] = login.split(':')
    // 连接页两栏：左侧文案、右侧表单。宽屏时表单在右侧约 3/4 处。
    // 这里不点坐标，直接调接口拿 Cookie 再塞给浏览器更稳。
    await cdp.eval(`(async () => {
      const r = await fetch('/api/v1/sessions', {
        method: 'POST',
        headers: {'Content-Type': 'application/json'},
        body: JSON.stringify({username: ${JSON.stringify(u)}, password: ${JSON.stringify(p)}}),
      });
      return r.status;
    })()`)
  }

  await cdp.send('Page.reload')
  await sleep(waitMs)

  if (script) {
    await cdp.eval(script)
    await sleep(1200)
  }

  const targets = routes.length ? routes : ['']
  for (const r of targets) {
    if (r) {
      await cdp.eval(`window.history.pushState({}, '', ${JSON.stringify(r)}); window.dispatchEvent(new PopStateEvent('popstate'))`)
      await sleep(1500)
    }
    const shotName = targets.length > 1 ? `${name}-${r.replace(/\W+/g, '_') || 'root'}` : name
    const res = await cdp.send('Page.captureScreenshot', { format: 'png' })
    const file = path.join(outDir, `${shotName}.png`)
    await writeFile(file, Buffer.from(res.data, 'base64'))
    console.log('截图', file)
  }

  ws.close()
} catch (e) {
  console.error('失败:', e.message)
  process.exitCode = 1
} finally {
  chrome.kill()
  await sleep(400)
  await rm(profile, { recursive: true, force: true }).catch(() => {})
}
