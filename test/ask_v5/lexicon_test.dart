import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/ask_v5/lexicon.dart';

const _sounds = {
  '青': ['qing'],
  '清': ['qing'],
  '卿': ['qing'],
  '枫': ['feng'],
  '峰': ['feng'],
  '锋': ['feng'],
  '风': ['feng'],
  '灯': ['deng'],
  '登': ['deng'],
  '约': ['yue'],
  '乐': ['le', 'yue'],
  '晨': ['chen'],
  '岑': ['cen'],
  '静': ['jing'],
  '金': ['jin'],
  '之': ['zhi'],
  '时': ['shi'],
};

VisibleLexicon lex({
  List<String> names = const [],
  List<String> raw = const [],
}) => VisibleLexicon(names: names, paragraphs: raw, pinyin: _sounds);

void main() {
  test('label candidates, keep ties, suppress already visible spellings', () {
    final words = lex(names: ['青枫', '清风']);
    expect(words.suggest('卿峰是谁？'), ['卿峰 → 清风', '卿峰 → 青枫']);
    expect(words.suggest('清风和青枫'), isEmpty);
    expect(lex(names: ['青枫'], raw: ['远处的清风']).suggest('清风是谁？'), isEmpty);
    expect(lex().suggest('卿峰是谁？'), isEmpty);
  });

  test('visible raw text may add a term without a published name', () {
    final early = lex(raw: ['青枫在塔顶。']);
    final later = lex(raw: ['青枫在塔顶。', '守灯人，青枫．伊兰。', '「长明灯」']);
    expect(early.suggest('清风和长明登'), isEmpty);
    expect(later.suggest('清风和长明登'), ['长明登 → 长明灯', '清风 → 青枫']);
    expect(early.suggest('清风和长明登'), isEmpty);
  });

  test('a short quote fragment needs repeated support', () {
    expect(lex(raw: ['「明灯」']).suggest('明登'), isEmpty);
    expect(lex(raw: ['《明灯》', '『明灯』']).suggest('明登'), ['明登 → 明灯']);
  });

  test('common prefixes, polyphonic characters and fuzzy syllables', () {
    final words = lex(names: ['小乐同学', '小乐安', '晨风塔', '静海湾']);
    expect(words.suggest('小约呢'), ['小约 → 小乐']);
    expect(words.suggest('岑风塔'), ['岑风塔 → 晨风塔']);
    expect(words.suggest('金海湾'), ['金海湾 → 静海湾']);
    expect(words.suggest('小猫呢'), isEmpty);
    expect(lex(names: ['晨风']).suggest('岑风'), isEmpty);
  });

  test('long terms may include an interior spelling error', () {
    final words = lex(raw: ['以前叫「青枫之灯塔」。']);
    expect(words.suggest('青风时登塔'), ['青风时登塔 → 青枫之灯塔']);
    expect(words.suggest('时枫之灯塔'), isEmpty);
    expect(words.suggest('青时金灯塔'), isEmpty);
  });

  test('a short fragment cannot cut through a nearby name', () {
    final words = lex(names: ['灯青', '清风塔']);
    expect(words.suggest('登清风塔'), isEmpty);
    expect(words.suggest('登清峰塔'), ['清峰塔 → 清风塔']);
    expect(words.suggest('登清'), ['登清 → 灯青']);
  });

  test('Latin word distance and case', () {
    final words = lex(names: ['Emilia', 'Alexander']);
    expect(words.suggest('Is Emillia here?'), ['Emillia → Emilia']);
    expect(words.suggest('ALEXANDER'), isEmpty);
    expect(words.suggest('Alexnder'), ['Alexnder → Alexander']);
    expect(words.suggest('Alexndar'), ['Alexndar → Alexander']);
    expect(words.suggest('Emra'), isEmpty);
  });

  test('deduplicate and bound the serialized hint list', () {
    final short = lex(names: ['明灯', '夜灯', '路灯', '星灯', '雪灯', '塔灯']);
    final many = short.suggest('明登 夜登 路登 星登 雪登 塔登 夜登');
    expect(many.toSet(), hasLength(5));
    final long = lex(names: [for (final c in '甲乙丙丁戊己'.split('')) '${c * 11}灯']);
    final hints = long.suggest(
      [for (final c in '甲乙丙丁戊己'.split('')) '${c * 11}登'].join(' '),
    );
    expect(hints, isNotEmpty);
    expect(utf8.encode(jsonEncode(hints)).length, lessThanOrEqualTo(250));
    expect(short.suggest('路登 路登 路登'), ['路登 → 路灯']);
  });
}
