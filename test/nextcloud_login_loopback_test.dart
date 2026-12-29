@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crisp_cloud/services/nextcloud_login_flow.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'browser login can use a clean route under the same installation',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final root = 'http://127.0.0.1:${server.port}/campus/cloud';
      final requests = <(String, String, String)>[];
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        requests.add((request.method, request.uri.path, body));
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/campus/cloud/login/v2':
            response.write(
              jsonEncode({
                'login': '$root/login/v2/flow/session',
                'poll': {'endpoint': '$root/login/v2/poll', 'token': 'fixture'},
              }),
            );
          case '/campus/cloud/login/v2/poll':
            response.write(
              jsonEncode({
                'server': root,
                'loginName': 'user',
                'appPassword': 'fixture-password',
              }),
            );
          default:
            response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      });
      final flow = await NextcloudLoginFlow.start(Uri.parse('$root/'));
      addTearDown(flow.close);
      expect(flow.loginUrl.toString(), '$root/login/v2/flow/session');
      final result = await flow.poll();
      expect(result?.server, Uri.parse(root));
      expect(result?.loginName, 'user');
      expect(requests, [
        ('POST', '/campus/cloud/index.php/login/v2', ''),
        ('POST', '/campus/cloud/login/v2', ''),
        ('POST', '/campus/cloud/login/v2/poll', 'token=fixture'),
      ]);
    },
  );
}
