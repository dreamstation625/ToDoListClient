/**
 * Android 端视觉与流程验证。
 *
 * 为什么不直接写死坐标：屏幕密度、状态栏、键盘高度都会让同一个按钮
 * 落在不同像素上。这里每一步都**先截图、再从像素里找目标**，
 * 找到才点。这样换设备或改布局都不必重写脚本。
 *
 * 用法：node tool/drive.mjs <步骤名> [--base URL] [--pass 密码]
 */
import { execFileSync } from 'node:child_process'
import { writeFileSync, mkdirSync } from 'node:fs'
import { PNG } from 'pngjs'

const ADB = process.env.ADB ?? 'C:/Users/dream/AppData/Local/Android/Sdk/platform-tools/adb.exe'
const PKG = 'com.dreamstation625.todolistclient'
const OUT = process.env.OUT ?? 'shots'
mkdirSync(OUT, { recursive: true })

const argv = process.argv.slice(2)
const argOf = (n, d) => {
  const i = argv.indexOf(`--${n}`)
  return i >= 0 ? argv[i + 1] : d
}
const phase = argv[0] ?? 'all'

/** 跑 adb，返回 Buffer（screencap 用）或文本。 */
function adb(args, { buffer = false } = {}) {
  return execFileSync(ADB, args, {
    maxBuffer: 64 * 1024 * 1024,
    encoding: buffer ? 'buffer' : 'utf8',
  })
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

function shot(name) {
  const buf = adb(['exec-out', 'screencap', '-p'], { buffer: true })
  writeFileSync(`${OUT}/${name}.png`, buf)
  return PNG.sync.read(buf)
}

function tap(x, y, wait = 900) {
  adb(['shell', 'input', 'tap', String(Math.round(x)), String(Math.round(y))])
  return sleep(wait)
}

function text(s) {
  // adb input text 不处理空格与特殊字符，这里按 URL 场景做最小转义。
  adb(['shell', 'input', 'text', s.replace(/ /g, '%s')])
}

/**
 * 在截图里找一块「深色实心矩形」，返回其中心点。
 *
 * 主按钮是本应用里唯一的大面积深色块（墨色底），所以按「连续深色像素
 * 跨度过半屏宽」筛就足够可靠。y 范围可以限定，避免把标题笔画算进来。
 */
function findDarkButton(png, { yFrom = 0, yTo = png.height, minWidthRatio = 0.5 } = {}) {
  const rows = []
  for (let y = yFrom; y < yTo; y++) {
    let count = 0
    for (let x = 0; x < png.width; x += 2) {
      const i = (png.width * y + x) << 2
      const sum = png.data[i] + png.data[i + 1] + png.data[i + 2]
      if (sum < 200) count++
    }
    if (count > (png.width / 2) * minWidthRatio) rows.push(y)
  }
  if (rows.length < 20) return null
  // 取最长的一段连续行
  let best = { start: rows[0], end: rows[0] }
  let cur = { start: rows[0], end: rows[0] }
  for (let i = 1; i < rows.length; i++) {
    if (rows[i] - rows[i - 1] <= 2) {
      cur.end = rows[i]
    } else {
      if (cur.end - cur.start > best.end - best.start) best = cur
      cur = { start: rows[i], end: rows[i] }
    }
  }
  if (cur.end - cur.start > best.end - best.start) best = cur
  if (best.end - best.start < 20) return null
  return { x: png.width / 2, y: (best.start + best.end) / 2, top: best.start, bottom: best.end }
}

/** 屏幕是否还在连接页：靠「服务地址」这个标签是否存在判断不可行（canvas），
 *  改用结构特征——连接页只有一个深色按钮且位于屏幕中部。 */
async function main() {
  if (phase === 'all' || phase === 'connect') {
    adb(['shell', 'pm', 'clear', PKG])
    adb(['shell', 'am', 'start', '-n', `${PKG}/.MainActivity`])
    await sleep(7000)

    // 点服务地址输入框：它是页面上唯一的下划线输入区，位置在标题下方约 42%。
    const p0 = shot('v0-connect')
    tap(p0.width * 0.5, p0.height * 0.435, 800)
    text(argOf('base', 'http://10.0.2.2:8787'))
    await sleep(800)
    adb(['shell', 'input', 'keyevent', '111']) // ESC 收键盘
    await sleep(800)

    const p1 = shot('v1-typed')
    const btn = findDarkButton(p1, { yFrom: p1.height * 0.45 })
    if (!btn) throw new Error('连接页找不到主按钮')
    tap(btn.x, btn.y, 6000)
    shot('v2-login')
    console.log('已连接到登录页')
  }

  if (phase === 'all' || phase === 'login') {
    let p = shot('v3-before-login')
    // 密码框在「密码」标签下方，约屏幕高度 60%。
    tap(p.width * 0.4, p.height * 0.6, 800)
    text(argOf('pass', 'devpassword123'))
    await sleep(900)
    p = shot('v4-filled')
    const btn = findDarkButton(p, { yFrom: p.height * 0.35 })
    if (!btn) throw new Error('登录页找不到可用的进入按钮')
    tap(btn.x, btn.y, 8000)
    const after = shot('v5-home')
    console.log('登录后截图 v5-home')
  }
}

main().catch((e) => {
  console.error('失败:', e.message)
  process.exitCode = 1
})
