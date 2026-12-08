import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/utils/music_channels.dart';

Channel _channel(String name, {String group = '', String? original}) => Channel(
      id: 'playlist::$name',
      rawId: name,
      playlistId: 'playlist',
      name: name,
      originalName: original,
      group: group,
      url: 'http://127.0.0.1/$name.m3u8',
    );

void main() {
  test('a music or radio name is a music channel', () {
    expect(isMusicOrRadioChannel(_channel('MTV Music')), isTrue);
    expect(isMusicOrRadioChannel(_channel('BBC Radio 1')), isTrue);
    expect(isMusicOrRadioChannel(_channel('Club Hits')), isTrue);
    expect(isMusicOrRadioChannel(_channel('Absolute FM 105')), isTrue);
  });

  test('the category counts when the name does not', () {
    expect(
        isMusicOrRadioChannel(_channel('Channel 41', group: 'Music Choice')),
        isTrue);
    expect(isMusicOrRadioChannel(_channel('Easy', group: 'Radio')), isTrue);
  });

  test('the provider name still counts after a rename', () {
    expect(
        isMusicOrRadioChannel(_channel('My station',
            original: 'Radio Italia', group: 'Italian')),
        isTrue);
  });

  test('a picture channel is not a music channel', () {
    expect(isMusicOrRadioChannel(_channel('Sky Sports Main Event')), isFalse);
    expect(
        isMusicOrRadioChannel(_channel('TNT', group: 'Sports')),
        isFalse);
    // "FM" only counts as its own word, so a name that merely contains those
    // letters is not swept up.
    expect(isMusicOrRadioChannel(_channel('Infomercial TV')), isFalse);
    expect(isMusicOrRadioChannel(null), isFalse);
  });
}
