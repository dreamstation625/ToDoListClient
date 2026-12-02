import 'package:flutter_test/flutter_test.dart';
import 'package:todolistclient/data/api_client.dart';

/// Cookie 解析单独测，因为这个问题**只在真机上暴露**：
/// 手写的测试数据往往是最理想的「两条、带空格、无 Expires」形式，
/// 而真实服务端返回的是逗号紧接、中间夹着日期逗号的形态。
///
/// 下面第一条用的就是从运行中的实例抓到的原文。
void main() {
  group('parseSetCookie', () {
    test('真实服务端的合并形态', () {
      // 三个坑都在这一条里：
      //   - 合并处逗号后没有空格（`SameSite=Lax,tdc_csrf=`）；
      //   - Expires 日期自身含逗号（`Fri, 01 Jan 2027`）；
      //   - 属性里还有若干分号。
      const raw =
          'tdc_session=hBKJ0SSIDG1oEUP2MBVwWTIFyo4SlC_N1vgowDlVo34; Path=/; '
          'Expires=Fri, 01 Jan 2027 06:27:27 GMT; HttpOnly; SameSite=Lax,'
          'tdc_csrf=wD9AJkwNRGCEfFYU8EbnqCSTH8nv9758; Path=/; '
          'Expires=Fri, 01 Jan 2027 06:27:27 GMT; SameSite=Lax';

      final cookies = parseSetCookie(raw);
      expect(cookies.length, 2, reason: '只应识别出两条 Cookie，不能把 Expires 当成 Cookie');
      expect(cookies[0].name, 'tdc_session');
      expect(cookies[0].value, 'hBKJ0SSIDG1oEUP2MBVwWTIFyo4SlC_N1vgowDlVo34');
      expect(cookies[1].name, 'tdc_csrf');
      expect(cookies[1].value, 'wD9AJkwNRGCEfFYU8EbnqCSTH8nv9758');
    });

    test('单条带空格分隔也能解析', () {
      final cookies = parseSetCookie('tdc_csrf=abc123; Path=/; SameSite=Lax');
      expect(cookies.length, 1);
      expect(cookies.single.name, 'tdc_csrf');
      expect(cookies.single.value, 'abc123');
    });

    test('空值表示清除该 Cookie', () {
      final cookies = parseSetCookie('tdc_csrf=; Path=/; Max-Age=0');
      expect(cookies.single.value, isEmpty);
    });

    test('值里含等号时只按第一个等号切', () {
      // base64 风格的令牌尾部常有 `=`。
      final cookies = parseSetCookie('tdc_session=abc==; Path=/');
      expect(cookies.single.name, 'tdc_session');
      expect(cookies.single.value, 'abc==');
    });

    test('日期里的逗号不会被当成 Cookie 分隔', () {
      // 这是最容易写错的一处：Expires 的 `Fri, 01 Jan` 里那个逗号
      // 后面是空格加数字，不满足「紧跟 name=」，必须忽略。
      final cookies = parseSetCookie(
        'tdc_session=abc; Expires=Wed, 21 Oct 2026 07:28:00 GMT',
      );
      expect(cookies.length, 1);
      expect(cookies.single.value, 'abc');
    });
  });

  group('会话令牌', () {
    test('恢复后令牌可用', () {
      final client = ApiClient(baseUrl: 'http://x');
      client.restoreSession({
        'cookie.tdc_session': 'sess',
        'cookie.tdc_csrf': 'tok',
        'csrf': 'tok',
      });
      expect(client.csrfToken, 'tok');
      expect(client.hasSession, isTrue);

      client.clearSession();
      expect(client.csrfToken, isNull);
      expect(client.hasSession, isFalse);
    });
  });

  group('写请求的令牌前置校验', () {
    test('没有令牌时写请求在本地就失败', () async {
      // 不发出去的好处：错误信息指向「重新登录」，
      // 而不是服务端那句看不出根因的 403「禁止访问」。
      final client = ApiClient(baseUrl: 'http://127.0.0.1:1');
      await expectLater(
        client.send('POST', '/api/v1/tasks', body: {'title': 'x'}),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'client.csrf_missing'),
        ),
      );
    });

    test('登录与建号不需要令牌', () async {
      // 这两个请求的目的就是拿令牌。它们应当被发出去
      //（连不上是网络错误，而不是 csrf_missing）。
      final client = ApiClient(baseUrl: 'http://127.0.0.1:1');
      for (final path in ['/api/v1/sessions', '/api/v1/setup']) {
        await expectLater(
          client.send('POST', path, body: {}),
          throwsA(
            isA<ApiException>().having((e) => e.code, 'code', isNot('client.csrf_missing')),
          ),
        );
      }
    });

    test('子路径部署下同样放行登录', () async {
      // 反代挂在 /todo/ 时必须照样放行，否则子路径部署无法登录。
      final client = ApiClient(baseUrl: 'http://127.0.0.1:1/todo');
      await expectLater(
        client.send('POST', '/todo/api/v1/sessions', body: {}),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', isNot('client.csrf_missing')),
        ),
      );
    });

    test('GET 不需要令牌', () async {
      final client = ApiClient(baseUrl: 'http://127.0.0.1:1');
      await expectLater(
        client.send('GET', '/api/v1/meta'),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', isNot('client.csrf_missing')),
        ),
      );
    });
  });
}
