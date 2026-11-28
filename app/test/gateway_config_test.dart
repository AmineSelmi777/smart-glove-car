import 'package:flutter_test/flutter_test.dart';
import 'package:smart_glove_app/data/gateway_client.dart';

void main() {
  test('WebSocket URL carries the token when there is one', () {
    const withToken = GatewayConfig(host: '192.168.100.7', token: 'abc.def.ghi');
    expect(withToken.wsUri.toString(), 'ws://192.168.100.7:8080/ws?token=abc.def.ghi');
    expect(withToken.headers['Authorization'], 'Bearer abc.def.ghi');
  });

  test('no token: plain URL and no Authorization header', () {
    const open = GatewayConfig(host: 'localhost', secure: true);
    expect(open.wsUri.toString(), 'wss://localhost:8080/ws');
    expect(open.headers, isEmpty);
  });
}
