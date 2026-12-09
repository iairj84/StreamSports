import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/player_screen.dart';

void main() {
  test('the failover notice clears itself after five seconds', () {
    expect(failoverNoticeDuration, const Duration(seconds: 5));
    expect(failoverNoticeDuration.inMilliseconds, 5000);
  });
}
