import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/radio/radio_frequency.dart';

void main() {
  test('a frequency is read out of a station name', () {
    for (final (name, number, band, rest) in [
      ('Non-stop Hits 98.8 FM', '98.8', 'FM', 'Non-stop Hits'),
      ('98,8 Kiss FM', '98.8', 'FM', 'Kiss FM'),
      ('KEXP 90.3', '90.3', 'FM', 'KEXP'),
      ('Antenne (100.4 MHz)', '100.4', 'FM', 'Antenne'),
      ('Z100.3', '100.3', 'FM', 'Z'),
      ('Q 107 FM', '107', 'FM', 'Q'),
      ('WFAN 660 AM', '660', 'AM', 'WFAN'),
      ('1010 kHz WINS', '1010', 'AM', 'WINS'),
      ('101.1 FM', '101.1', 'FM', '101.1 FM'),
    ]) {
      final frequency = radioFrequencyOf(name);
      expect(frequency?.number, number, reason: name);
      expect(frequency?.band, band, reason: name);
      expect(radioNameWithout(name, frequency!), rest, reason: name);
    }
  });

  test('other numbers are no frequency', () {
    for (final name in [
      'BBC Radio 6 Music',
      'Jazz24',
      'Top 100',
      'Hits 1990',
      'SomaFM: Groove Salad (128k AAC)',
      '181.FM Awesome 80s',
      'Radio 45.2',
      'Station 192.168.98.8',
      '',
    ]) {
      expect(radioFrequencyOf(name), isNull, reason: name);
    }
  });
}
