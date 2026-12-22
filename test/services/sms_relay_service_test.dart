import 'package:flutter_test/flutter_test.dart';
import 'package:nlpa2/services/sms_relay_service.dart';

void main() {
  test('accepts an absolute HTTPS webhook URL', () {
    expect(
      SmsRelayService.isSecureEndpoint('https://relay.example.net/api/sms'),
      isTrue,
    );
  });

  test('accepts private LAN, loopback, and Tailscale HTTP webhook URLs', () {
    for (final endpoint in [
      'http://127.0.0.1:9787/webhook',
      'http://localhost:9787/webhook',
      'http://192.168.1.50:9787/webhook',
      'http://10.0.0.12:9787/webhook',
      'http://172.20.1.5:9787/webhook',
      'http://100.100.10.20:9787/webhook',
    ]) {
      expect(SmsRelayService.isSecureEndpoint(endpoint), isTrue, reason: endpoint);
    }
  });

  test('rejects URLs that could expose credentials or weaken transport', () {
    for (final endpoint in [
      'http://relay.example.net/api/sms',
      'https://user@relay.example.net/api/sms',
      'https://relay.example.net/api/sms#fragment',
      'https:///api/sms',
      'https://relay.example.net:99999/api/sms',
    ]) {
      expect(SmsRelayService.isSecureEndpoint(endpoint), isFalse);
    }
  });

  test('validates self-hosted, official, and full-import Bark URLs', () {
    for (final url in [
      '',
      'https://api.day.app',
      'https://bark.example.com',
      'https://bark.example.com:8443/bark',
      'http://192.168.1.50:8080',
      'http://100.100.10.20:8080',
    ]) {
      expect(SmsRelayService.isValidBarkServerUrl(url), isTrue, reason: url);
    }
    for (final url in [
      'http://bark.example.com',
      'https://bark.example.com/push?foo=bar',
      'https://user@bark.example.com',
      'https://api.day.app/SecretKeyShouldNotBeInServerUrl',
    ]) {
      expect(SmsRelayService.isValidBarkServerUrl(url), isFalse, reason: url);
    }
    expect(
      SmsRelayService.isValidBarkFullUrl('https://api.day.app/MyKey123/'),
      isTrue,
    );
    expect(
      SmsRelayService.isValidBarkFullUrl('https://bark.example.com/sub/MyKey123'),
      isTrue,
    );
    expect(
      SmsRelayService.isValidBarkFullUrl('https://api.day.app/push'),
      isFalse,
    );
  });

  test('parses Bark fields in SmsRelayConfiguration and SmsHistoryEntry', () {
    final cfg = SmsRelayConfiguration.fromPlatform({
      'mode': SmsRelayMode.telegram,
      'enabled': false,
      'barkEnabled': true,
      'barkServerUrl': 'https://bark.example.com',
      'barkKeyConfigured': true,
      'barkGroup': 'MyRouter',
      'barkPushSms': true,
      'barkPushCalls': true,
      'barkPushSwitch': true,
      'barkPushBattery': false,
      'barkLastDeliveryAtMillis': 1700000000000,
    });
    expect(cfg.barkEnabled, isTrue);
    expect(cfg.barkServerUrl, 'https://bark.example.com');
    expect(cfg.barkKeyConfigured, isTrue);
    expect(cfg.barkGroup, 'MyRouter');
    expect(cfg.barkPushBattery, isFalse);
    expect(cfg.barkToJson()['serverUrl'], 'https://bark.example.com');

    final entry = SmsHistoryEntry.fromPlatform({
      'id': 'bark-1',
      'sender': 'Bank',
      'body': 'Code 123456',
      'otp': '123456',
      'receivedAtMillis': 1700000000000,
      'mode': SmsRelayMode.bark,
      'delivered': true,
    });
    expect(entry.mode, SmsRelayMode.bark);
  });
}
