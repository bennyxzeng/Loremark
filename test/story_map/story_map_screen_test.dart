import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_map/chapter_digest_view.dart';
import 'package:loremark/story_map/character_card_view.dart';
import 'package:loremark/story_map/character_graph_view.dart';
import 'package:loremark/story_map/character_list_view.dart';
import 'package:loremark/story_map/graph_guide_sheet.dart';
import 'package:loremark/story_map/label_guide_sheet.dart';
import 'package:loremark/story_map/story_facts.dart';
import 'package:loremark/story_map/story_map_screen.dart';
import 'package:loremark/story_model/story_model.dart';
import 'package:loremark/story_model/story_snapshot.dart';
import 'package:loremark/theme/loremark_theme.dart';

import '../story_model/story_model_fixture.dart';

void main() {
  Future<void> pumpStoryMap(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: StoryMapScreen(model: storyModelFixture())),
      ),
    );
  }

  Future<void> showTab(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  List<String> tagsOf(WidgetTester tester, String fact) => [
    for (final tag in tester.widgetList<FactTag>(
      find.descendant(
        of: find.widgetWithText(FactTile, fact),
        matching: find.byType(FactTag),
      ),
    ))
      tag.label,
  ];

  Future<void> showPage(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byType(ChoiceChip),
        matching: find.textContaining(label),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The last because the page bar above the list scrolls too.
  final factList = find
      .descendant(
        of: find.byType(ChapterDigestView),
        matching: find.byType(Scrollable),
      )
      .last;

  Future<void> slideToFirstChapter(WidgetTester tester) async {
    await tester.drag(find.byType(Slider), const Offset(-1000, 0));
    await tester.pumpAndSettle();
  }

  final fullscreenButton = find.byTooltip('View full screen');

  group('the compact timeline', () {
    final chapter = find.text('Known by the end of Chapter 2: The Letter');
    final segment = find.text('Characters');
    final guide = find.byTooltip('Label guide');

    Future<void> pumpLongLists(
      WidgetTester tester, {
      bool keepOpen = false,
    }) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final json = storyModelFixtureJson();
      final entities = json['entities'] as List;
      final records = json['records'] as Map;
      final names = records['names'] as List;
      final events = records['events'] as List;
      final event = events.last as Map<String, dynamic>;
      for (var index = 0; index < 35; index++) {
        entities.add({
          'id': 'extra-$index',
          'kind': 'character',
          'introduced_revision': 2,
        });
        names.add({
          'id': 'name-$index',
          'introduced_revision': 2,
          'learned_in_section_id': 's2',
          'payload': {'entity_id': 'extra-$index', 'text': 'Visitor $index'},
          'evidence': [],
        });
        events.add({
          ...event,
          'id': 'event-$index',
          'payload': {
            ...event['payload'] as Map<String, dynamic>,
            'description': 'Visitor $index walks to the harbor.',
            'narrative_order': index + 3,
          },
        });
      }
      final latest = (json['processed_sections'] as List).first as Map;
      latest['quotes_checked'] = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLoremarkTheme(),
          home: Scaffold(
            body: StoryMapScreen(
              model: StoryModel.fromJson(json),
              keepTimelineOpen: keepOpen,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Characters scrolls its search away and floats the timeline back',
      (tester) async {
        await pumpLongLists(tester);
        await showTab(tester, 'Characters');
        final list = find.byType(CharacterListView);
        final search = find.byType(TextField);
        final expandedY = tester.getCenter(segment).dy;
        expect(search.hitTestable(), findsOne);

        await tester.drag(list, const Offset(0, -300));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final midCollapseY = tester.getCenter(segment).dy;
        expect(midCollapseY, lessThan(expandedY));
        await tester.pumpAndSettle();
        final collapsedY = tester.getCenter(segment).dy;
        expect(collapsedY, lessThan(midCollapseY));
        expect(chapter.hitTestable(), findsNothing);
        expect(search.hitTestable(), findsNothing);
        expect(segment.hitTestable(), findsOne);

        await tester.drag(list, const Offset(0, 45));
        await tester.pumpAndSettle();
        expect(tester.getCenter(segment).dy, expandedY);
        expect(chapter.hitTestable(), findsOne);
        expect(search.hitTestable(), findsNothing);

        await showTab(tester, 'Graph');
        expect(find.byType(Slider).hitTestable(), findsOne);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Overview pins the chips and the guide during list and chip scrolling',
      (tester) async {
        await pumpLongLists(tester);
        await showTab(tester, 'Overview');
        expect(find.textContaining('What’s new in'), findsNothing);
        expect(
          find.textContaining('weren’t checked against the book'),
          findsNothing,
        );

        final bar = find.descendant(
          of: find.byType(ChapterDigestView),
          matching: find.byType(SingleChildScrollView),
        );
        final guideBefore = tester.getCenter(guide);
        await tester.drag(bar, const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(tester.getCenter(guide), guideBefore);
        await tester.ensureVisible(
          find.widgetWithText(ChoiceChip, 'Events 37'),
        );
        await tester.pumpAndSettle();
        await showPage(tester, 'Events');
        expect(find.byType(Divider), findsWidgets);

        await tester.drag(factList, const Offset(0, -300));
        await tester.pumpAndSettle();
        expect(chapter.hitTestable(), findsNothing);
        expect(segment.hitTestable(), findsOne);
        expect(tester.getCenter(guide).dx, guideBefore.dx);
        expect(tester.getCenter(guide).dy, lessThan(guideBefore.dy));
        expect(bar.hitTestable(), findsOne);

        await tester.drag(factList, const Offset(0, 45));
        await tester.pumpAndSettle();
        expect(chapter.hitTestable(), findsOne);
        expect(tester.getCenter(guide), guideBefore);
        await tester.tap(guide);
        await tester.pumpAndSettle();
        expect(find.byType(LabelGuideView), findsOne);
      },
    );

    testWidgets('keeps the timeline open while a card is expanded', (
      tester,
    ) async {
      await pumpLongLists(tester, keepOpen: true);
      await showTab(tester, 'Characters');
      final expandedY = tester.getCenter(segment).dy;
      await tester.drag(find.byType(CharacterListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(chapter.hitTestable(), findsOne);
      expect(tester.getCenter(segment).dy, expandedY);
    });
  });

  testWidgets('starts at the latest chapter with the graph', (tester) async {
    await pumpStoryMap(tester);

    expect(find.text('Known by the end of Chapter 2: The Letter'), findsOne);
    expect(find.byType(CharacterGraphView), findsOne);
  });

  // Issue #111: TalkBack read the graph as "unlabeled".
  testWidgets('a screen reader hears what the graph is, not a bare button', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpStoryMap(tester);

    final graph = find.bySemanticsLabel(
      RegExp(r'^Character graph: \d+ names? and \d+ connections?\. '),
    );
    expect(graph, findsOne);
    // A double-tap would land on whatever is drawn mid-graph; the
    // Characters tab is the way in instead.
    expect(
      tester
          .getSemantics(graph)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isFalse,
    );
    semantics.dispose();
  });

  testWidgets('character list follows the chapter slider', (tester) async {
    await pumpStoryMap(tester);
    await showTab(tester, 'Characters');

    expect(find.text('Mara Quinn'), findsOne);
    expect(find.text('Elian'), findsOne);

    await slideToFirstChapter(tester);

    expect(find.text('Known by the end of Chapter 1: Arrival'), findsOne);
    expect(find.text('Mara'), findsOne);
    expect(find.text('Mara Quinn'), findsNothing);
    expect(find.text('Elian'), findsNothing);
  });

  group('long section titles', () {
    // Sections without a number go by their whole title.
    Future<void> pumpLongTitles(
      WidgetTester tester, {
      int? finishedSections,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final json = storyModelFixtureJson()
        ..['processed_sections'] = [
          for (final (id, order, title) in [
            ('s2', 2, 'BIBLIOGRAPHY'),
            ('s1', 1, 'SECTION IV FAIRY STORIES—MODERN FANTASTIC TALES'),
          ])
            {'section_id': id, 'section_order': order, 'title': title},
        ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryMapScreen(
              model: StoryModel.fromJson(json),
              finishedSections: finishedSections,
            ),
          ),
        ),
      );
    }

    testWidgets('leave the slider its width', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpLongTitles(tester);

      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(Slider)).width, 390 - 32);
      // Without names at the ends, a screen reader says where the slider is.
      expect(
        find.semantics.byValue('2 of 2').evaluate().single,
        isSemantics(label: 'BIBLIOGRAPHY', isSlider: true),
      );
      semantics.dispose();
    });

    testWidgets('keep the show-anyway button off the edges', (tester) async {
      await pumpLongTitles(tester, finishedSections: 0);

      final button = tester.getRect(find.byType(FilledButton));
      expect(button.left, greaterThanOrEqualTo(32));
      expect(button.right, lessThanOrEqualTo(390 - 32));
      final label = tester.widget<Text>(find.textContaining('anyway'));
      expect(label.textAlign, TextAlign.center);
    });
  });

  testWidgets('search filters by name and alias', (tester) async {
    await pumpStoryMap(tester);
    await showTab(tester, 'Characters');

    await tester.enterText(find.byType(TextField), 'harbor girl');
    await tester.pump();

    expect(find.text('Mara Quinn'), findsOne);
    expect(find.text('Elian'), findsNothing);
  });

  testWidgets('tapping a character opens its card', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpStoryMap(tester);
    await showTab(tester, 'Characters');

    await tester.tap(find.text('Mara Quinn'));
    await tester.pumpAndSettle();

    expect(find.text('character · First seen in Chapter 1'), findsOne);
    expect(find.text('Also known as the harbor girl'), findsOne);
    expect(find.text('role: dock clerk'), findsOne);
    expect(tagsOf(tester, 'role: dock clerk'), ['explicit']);
    expect(find.text('age: sixteen'), findsNothing);
  });

  // The top card only, as the character list behind it has the names too.
  final topCard = find.byType(CharacterCardView).last;

  Future<void> openCard(WidgetTester tester, String name) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpStoryMap(tester);
    await showTab(tester, 'Characters');
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
  }

  Finder onTopCard(Finder finder) =>
      find.descendant(of: topCard, matching: finder);

  Finder cardChip(String label) => find.descendant(
    of: onTopCard(find.byType(ChoiceChip)),
    matching: find.textContaining(label),
  );

  Future<void> showCardPage(WidgetTester tester, String label) async {
    // The chips scroll sideways once they don't fit.
    await tester.ensureVisible(cardChip(label));
    await tester.pumpAndSettle();
    await tester.tap(cardChip(label));
    await tester.pumpAndSettle();
  }

  /// The top card's chips, with the one showing in brackets.
  List<String> cardPages(WidgetTester tester) => [
    for (final chip in tester.widgetList<ChoiceChip>(
      onTopCard(find.byType(ChoiceChip)),
    ))
      chip.selected
          ? '[${(chip.label as Text).data}]'
          : (chip.label as Text).data!,
  ];

  testWidgets('cards group changes under what they did', (tester) async {
    await openCard(tester, 'Mara Quinn');
    await showCardPage(tester, 'Changes');

    expect(onTopCard(find.text('Replaced')), findsOne);
    expect(onTopCard(find.text('Retracted')), findsOne);
    expect(onTopCard(find.text('Answered')), findsNothing);
  });

  group('card pages', () {
    testWidgets('list each kind with its count, details first', (tester) async {
      await openCard(tester, 'Mara Quinn');

      // Mara has no questions, so that chip is left out.
      expect(cardPages(tester), [
        '[Details 1]',
        'Relationships 3',
        'Events 2',
        'Changes 2',
      ]);
    });

    testWidgets('start at the first kind the card has', (tester) async {
      await openCard(tester, 'Elian');

      expect(cardPages(tester), [
        '[Relationships 1]',
        'Events 2',
        'Questions 1',
      ]);
    });

    testWidgets('show one kind at a time', (tester) async {
      await openCard(tester, 'Mara Quinn');

      expect(onTopCard(find.text('role: dock clerk')), findsOne);
      expect(onTopCard(find.byType(FactLink)), findsNothing);

      await showCardPage(tester, 'Relationships');

      expect(onTopCard(find.text('role: dock clerk')), findsNothing);
      expect(onTopCard(find.byType(FactLink)), findsNWidgets(3));
    });

    testWidgets('a card opened from a link starts at its first kind', (
      tester,
    ) async {
      await openCard(tester, 'Elian');

      await tester.tap(onTopCard(find.widgetWithText(FactLink, 'Mara Quinn')));
      await tester.pumpAndSettle();

      expect(find.byType(CharacterCardView), findsNWidgets(2));
      expect(cardPages(tester).first, '[Details 1]');
      expect(onTopCard(find.text('role: dock clerk')), findsOne);
    });

    group('scrolled down', () {
      final pageBar = find.byWidgetPredicate((widget) => widget is FactPageBar);

      // Enough of each for both pages to scroll well past the header.
      Future<void> pumpLongCard(WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final json = storyModelFixtureJson();
        final records = json['records'] as Map<String, dynamic>;
        Map<String, dynamic> record(int n, Map<String, dynamic> payload) => {
          'id': 'x$n',
          'introduced_revision': 1,
          'learned_in_section_id': 's1',
          'legacy_id': null,
          'payload': payload,
          'evidence': <Map<String, dynamic>>[],
        };
        for (var n = 0; n < 20; n++) {
          (records['events'] as List).add(
            record(n, {
              'description': 'Mara does thing $n.',
              'participant_ids': ['c001'],
              'location_id': null,
              'narrative_order': 10 + n,
              'temporal_context': 'current',
              'story_time': null,
              'assertion': 'explicit',
              'attributed_to_id': null,
            }),
          );
          (records['relationships'] as List).add(
            record(100 + n, {
              'source_id': 'c001',
              'target_id': 'c003',
              'label': 'owes_$n',
              'description': 'Mara owes Elian $n.',
              'assertion': 'explicit',
              'attributed_to_id': null,
              'temporal_context': 'current',
            }),
          );
        }
        final model = StoryModel.fromJson(json);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CharacterCardView(
                snapshot: StorySnapshot(model, model.sections.last),
                entityId: 'c001',
              ),
            ),
          ),
        );
        await showCardPage(tester, 'Events');
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
        await tester.pumpAndSettle();
      }

      testWidgets('the chips stay at the top', (tester) async {
        await pumpLongCard(tester);

        expect(find.text('Mara Quinn').hitTestable(), findsNothing);
        expect(tester.getTopLeft(pageBar).dy, lessThan(10));
        expect(cardChip('Details').hitTestable(), findsOne);
      });

      testWidgets('another kind starts right under the chips', (tester) async {
        await pumpLongCard(tester);

        await showCardPage(tester, 'Relationships');

        expect(find.text('Mara Quinn').hitTestable(), findsNothing);
        final barBottom = tester.getBottomLeft(pageBar);
        final firstFact = tester.getTopLeft(find.byType(FactTile).first);
        expect(firstFact.dy, greaterThanOrEqualTo(barBottom.dy));
        expect(firstFact.dy, lessThan(barBottom.dy + 30));
      });
    });
  });

  group('relationship names on a card', () {
    Finder linkOnTopCard(String name) =>
        onTopCard(find.widgetWithText(FactLink, name));

    Future<void> openMarasCard(WidgetTester tester) async {
      await openCard(tester, 'Mara Quinn');
      await showCardPage(tester, 'Relationships');
    }

    testWidgets('link to the other end, not the card\'s own entity', (
      tester,
    ) async {
      await openMarasCard(tester);
      final snapshot = tester.widget<CharacterCardView>(topCard).snapshot;

      expect(
        [
          for (final link in tester.widgetList<FactLink>(
            find.descendant(of: topCard, matching: find.byType(FactLink)),
          ))
            link.name,
        ],
        unorderedEquals([
          'Harbor Guild',
          snapshot.displayName('c002'),
          'Elian',
        ]),
      );
    });

    testWidgets('each open its own card', (tester) async {
      await openMarasCard(tester);

      // "Elian sibling of Mara Quinn": Elian comes first in the row.
      await tester.tap(linkOnTopCard('Elian'));
      await tester.pumpAndSettle();

      expect(find.byType(CharacterCardView), findsNWidgets(2));
      expect(
        find.descendant(of: topCard, matching: find.text('Elian')),
        findsOne,
      );
      expect(
        find.descendant(
          of: topCard,
          matching: find.text('character · First seen in Chapter 2'),
        ),
        findsOne,
      );

      // The same row on Elian's card: Mara Quinn comes second.
      await tester.tap(linkOnTopCard('Mara Quinn'));
      await tester.pumpAndSettle();

      expect(find.byType(CharacterCardView), findsNWidgets(3));
      expect(
        find.descendant(
          of: topCard,
          matching: find.text('Also known as the harbor girl'),
        ),
        findsOne,
      );
    });

    testWidgets('open places and groups too', (tester) async {
      await openMarasCard(tester);

      await tester.tap(linkOnTopCard('Harbor Guild'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: topCard,
          matching: find.text('organization · First seen in Chapter 1'),
        ),
        findsOne,
      );
    });

    testWidgets('look like links, and the rest of the row doesn\'t', (
      tester,
    ) async {
      await openMarasCard(tester);
      final primary = Theme.of(tester.element(topCard)).colorScheme.primary;
      final link = linkOnTopCard('Elian');
      final linkStyle = tester
          .widget<Text>(find.descendant(of: link, matching: find.byType(Text)))
          .style!;
      final row = find.ancestor(of: link, matching: find.byType(FactTile));
      final rowStyle = tester
          .widget<Text>(
            find.descendant(of: row, matching: find.byType(Text)).first,
          )
          .style!;

      expect(linkStyle.color, primary);
      expect(linkStyle.decoration, TextDecoration.underline);
      expect(rowStyle.color, isNot(primary));
      expect(rowStyle.decoration, isNot(TextDecoration.underline));
      // Only the names are tappable, not the whole row.
      expect(
        find.ancestor(of: row, matching: find.byType(InkWell)),
        findsNothing,
      );
    });
  });

  testWidgets('overview lists what changed in the selected chapter', (
    tester,
  ) async {
    await pumpStoryMap(tester);
    await showTab(tester, 'Overview');

    expect(find.textContaining('What’s new in'), findsNothing);
    expect(
      find.textContaining('weren’t checked against the book'),
      findsNothing,
    );
    expect(find.text('Mara → Mara Quinn'), findsOne);

    await showPage(tester, 'Entities');

    expect(find.widgetWithText(ActionChip, 'Elian'), findsOne);

    await slideToFirstChapter(tester);
    expect(find.text('Known by the end of Chapter 1: Arrival'), findsOne);
  });

  testWidgets('events show the temporal context as the model words it', (
    tester,
  ) async {
    await pumpStoryMap(tester);
    await showTab(tester, 'Overview');
    await showPage(tester, 'Events');

    expect(tagsOf(tester, '1. Elian left home years ago.'), [
      'past',
      'explicit',
    ]);
    expect(find.textContaining('flashback'), findsNothing);
  });

  testWidgets('entity kinds show as the model words them', (tester) async {
    await pumpStoryMap(tester);

    expect(find.widgetWithText(FilterChip, 'organization'), findsOne);
    expect(find.widgetWithText(FilterChip, 'location'), findsOne);

    await showTab(tester, 'Overview');
    await slideToFirstChapter(tester);

    expect(find.text('New locations and organizations'), findsOne);

    await tester.tap(find.widgetWithText(ActionChip, 'Harbor Guild'));
    await tester.pumpAndSettle();

    expect(find.text('organization · First seen in Chapter 1'), findsOne);
  });

  testWidgets('facts show their default labels too', (tester) async {
    await pumpStoryMap(tester);
    await showTab(tester, 'Overview');
    await showPage(tester, 'Relationships');

    expect(tagsOf(tester, 'Elian sibling of Mara Quinn'), [
      'current',
      'explicit',
    ]);

    await showPage(tester, 'Events');

    expect(tagsOf(tester, '2. Elian hands Mara a letter.'), [
      'current',
      'explicit',
    ]);
  });

  group('overview pages', () {
    testWidgets('list each kind of fact with its count', (tester) async {
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');

      for (final label in [
        'Changes 3',
        'Entities 1',
        'Relationships 1',
        'Events 2',
        'Questions 1',
      ]) {
        expect(find.widgetWithText(ChoiceChip, label), findsOne, reason: label);
      }
    });

    testWidgets('leave out kinds the chapter has none of', (tester) async {
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');
      await slideToFirstChapter(tester);

      expect(find.textContaining('Changes'), findsNothing);
      expect(find.widgetWithText(ChoiceChip, 'Entities 3'), findsOne);
    });

    testWidgets('show one kind of fact at a time', (tester) async {
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');

      expect(find.text('Mara → Mara Quinn'), findsOne);
      expect(find.text('2. Elian hands Mara a letter.'), findsNothing);

      await showPage(tester, 'Events');

      expect(find.text('Mara → Mara Quinn'), findsNothing);
      expect(find.text('2. Elian hands Mara a letter.'), findsOne);
    });

    testWidgets('group changes under what they did', (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');
      double top(String text) => tester.getTopLeft(find.text(text)).dy;

      expect(
        [
          top('Replaced'),
          top('Mara → Mara Quinn'),
          top('Retracted'),
          top('No longer holds: age: sixteen'),
          top('Answered'),
          top('Who is the stranger? — He is Captain Vell.'),
        ],
        orderedEquals(
          [
            top('Replaced'),
            top('Mara → Mara Quinn'),
            top('Retracted'),
            top('No longer holds: age: sixteen'),
            top('Answered'),
            top('Who is the stranger? — He is Captain Vell.'),
          ]..sort(),
        ),
      );
    });

    testWidgets('mark the current one', (tester) async {
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');
      bool isSelected(String label) => tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label))
          .selected;

      expect(isSelected('Changes 3'), isTrue);
      expect(isSelected('Events 2'), isFalse);

      await showPage(tester, 'Events');

      expect(isSelected('Changes 3'), isFalse);
      expect(isSelected('Events 2'), isTrue);
    });

    testWidgets('stay on the same kind across chapters', (tester) async {
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');
      await showPage(tester, 'Events');

      await slideToFirstChapter(tester);

      expect(find.text('1. Mara arrives at the harbor.'), findsOne);
    });

    testWidgets('come back to a kind a chapter was missing', (tester) async {
      // Chapter 1 has no events here, and Events is not the first page.
      final json = storyModelFixtureJson();
      ((json['records'] as Map)['events'] as List).removeWhere(
        (record) => (record as Map)['learned_in_section_id'] == 's1',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryMapScreen(model: StoryModel.fromJson(json)),
          ),
        ),
      );
      await showTab(tester, 'Overview');
      await showPage(tester, 'Events');
      expect(find.text('2. Elian hands Mara a letter.'), findsOne);

      await slideToFirstChapter(tester);
      expect(find.textContaining('Events'), findsNothing);
      expect(find.widgetWithText(ActionChip, 'Mara'), findsOne);

      await tester.drag(find.byType(Slider), const Offset(1000, 0));
      await tester.pumpAndSettle();
      expect(find.text('2. Elian hands Mara a letter.'), findsOne);
    });

    testWidgets('start from the top', (tester) async {
      tester.view.physicalSize = const Size(800, 270);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');
      double scrolled() =>
          tester.state<ScrollableState>(factList).position.pixels;

      await tester.drag(factList, const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(scrolled(), greaterThan(0));

      await showPage(tester, 'Events');
      expect(scrolled(), 0);
    });

    testWidgets('say so when a chapter has nothing new', (tester) async {
      final json = storyModelFixtureJson();
      (json['processed_sections'] as List).add(<String, dynamic>{
        'section_id': 's3',
        'section_order': 3,
        'chapter_number': 3,
        'title': 'Chapter 3: Silence',
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryMapScreen(model: StoryModel.fromJson(json)),
          ),
        ),
      );
      await showTab(tester, 'Overview');

      expect(find.text('Nothing new in this chapter.'), findsOne);
      expect(find.byType(ChoiceChip), findsNothing);
    });
  });

  test('only the usual labels count as defaults', () {
    final defaults = [
      for (final label in [
        for (final time in TemporalContext.values) time.name,
        for (final assertion in Assertion.values) assertion.name,
      ])
        if (FactTag(label).isDefault) label,
    ];

    expect(defaults, ['current', 'explicit']);
  });

  group('label guide', () {
    final guideButton = find.byTooltip('Label guide');

    testWidgets('explains every label the model can use', (tester) async {
      tester.view.physicalSize = const Size(1000, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');

      await tester.tap(guideButton);
      await tester.pumpAndSettle();

      for (final label in [
        for (final context in TemporalContext.values) context.name,
        for (final assertion in Assertion.values) assertion.name,
      ]) {
        expect(
          find.descendant(
            of: find.byType(LabelGuideView),
            matching: find.text(label),
          ),
          findsOne,
          reason: label,
        );
      }
    });

    testWidgets('says which model label each change heading stands for', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');

      await tester.tap(guideButton);
      await tester.pumpAndSettle();

      final guide = find.byType(LabelGuideView);
      for (final (heading, label) in [
        ('Replaced', 'supersede'),
        ('Retracted', 'retract'),
        ('Answered', 'resolve'),
      ]) {
        expect(
          find.descendant(of: guide, matching: find.text(heading)),
          findsOne,
          reason: heading,
        );
        expect(
          find.descendant(
            of: guide,
            matching: find.textContaining('Model label: $label.'),
          ),
          findsOne,
          reason: label,
        );
      }
    });

    testWidgets('stays reachable while the chapter scrolls', (tester) async {
      await pumpStoryMap(tester);
      await showTab(tester, 'Overview');

      await tester.drag(factList, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(guideButton);
      await tester.pumpAndSettle();

      expect(find.byType(LabelGuideView), findsOne);
    });

    testWidgets('only the Overview tab has the button', (tester) async {
      await pumpStoryMap(tester);
      expect(guideButton, findsNothing);

      await showTab(tester, 'Characters');
      expect(guideButton, findsNothing);

      await showTab(tester, 'Overview');
      expect(guideButton, findsOne);
    });
  });

  group('graph guide', () {
    final guideButton = find.byTooltip('Graph guide');

    Future<void> pumpTallStoryMap(WidgetTester tester) async {
      // Tall enough for the whole guide to be built without scrolling.
      tester.view.physicalSize = const Size(1000, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpStoryMap(tester);
    }

    testWidgets('explains the graph in the model\'s words', (tester) async {
      await pumpTallStoryMap(tester);

      await tester.tap(guideButton);
      await tester.pumpAndSettle();

      expect(find.byType(GraphGuideView), findsOne);
      for (final heading in ['Nodes', 'Lines', 'Using the graph']) {
        expect(find.text(heading), findsOne);
      }
      for (final label in ['character', 'past', 'inferred or reported']) {
        expect(find.text(label), findsOne);
      }
      // The sheet covers the filter chips of the same names, which stay built.
      expect(find.text('organization'), findsNWidgets(2));
      expect(find.text('location'), findsNWidgets(2));
      expect(find.text('New or revealed in Chapter 2'), findsOne);
      expect(find.text('New in Chapter 2'), findsOne);
      expect(find.byType(GraphLegendSample), findsNWidgets(10));
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is GraphLegendSample && widget.label == 'member of',
        ),
        findsOne,
      );
    });

    testWidgets('follows the chapter slider', (tester) async {
      await pumpTallStoryMap(tester);
      await slideToFirstChapter(tester);

      await tester.tap(guideButton);
      await tester.pumpAndSettle();

      expect(find.text('New or revealed in Chapter 1'), findsOne);
      expect(find.text('New in Chapter 1'), findsOne);
    });

    testWidgets('closing it keeps the filters as they were', (tester) async {
      await pumpTallStoryMap(tester);
      final chip = find.widgetWithText(FilterChip, 'organization');
      await tester.tap(chip);
      await tester.pumpAndSettle();

      await tester.tap(guideButton);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(find.byType(GraphGuideView), findsNothing);
      expect(tester.widget<FilterChip>(chip).selected, isTrue);
    });

    testWidgets('only the graph has the graph controls', (tester) async {
      await pumpStoryMap(tester);
      expect(guideButton, findsOne);
      expect(fullscreenButton, findsOne);

      await showTab(tester, 'Characters');
      expect(guideButton, findsNothing);
      expect(fullscreenButton, findsNothing);

      await showTab(tester, 'Overview');
      expect(guideButton, findsNothing);
      expect(fullscreenButton, findsNothing);
    });
  });

  testWidgets(
    'full screen enlarges the current graph and keeps the inline view',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryMapScreen(
              model: storyModelFixture(),
              finishedSections: 1,
              hiddenInNext: const {'f004', 'f012', 'f014'},
            ),
          ),
        ),
      );

      final graph = find.byType(CharacterGraphView);
      final viewer = find.byType(InteractiveViewer);
      final groups = find.widgetWithText(FilterChip, 'organization');
      final guide = find.byTooltip('Graph guide');
      final exitFullscreen = find.byTooltip('Exit full screen');
      TransformationController controller() =>
          tester.widget<InteractiveViewer>(viewer).transformationController!;

      await tester.tap(groups);
      await tester.pumpAndSettle();
      final inlineSnapshot = tester.widget<CharacterGraphView>(graph).snapshot;
      final inlineHeight = tester.getSize(viewer).height;
      final inlineController = controller();
      inlineController.value = inlineController.value.clone()
        ..scaleByDouble(1.25, 1.25, 1.25, 1);
      await tester.pump();
      final inlineTransform = inlineController.value.clone();
      void expectFloatingControls(Finder fullscreen) {
        final canvas = tester.getRect(viewer);
        final filters = tester.getRect(groups);
        final help = tester.getRect(guide);
        final expand = tester.getRect(fullscreen);
        expect(filters.left - canvas.left, lessThan(20));
        expect(expand.right, closeTo(canvas.right, 20));
        expect(help.left, greaterThan(filters.right));
        for (final control in [filters, help, expand]) {
          expect(canvas.contains(control.center), isTrue);
          expect(control.top - canvas.top, lessThan(20));
        }
      }

      expectFloatingControls(fullscreenButton);
      final buttonOffset =
          tester.getCenter(fullscreenButton) - tester.getCenter(guide);
      expect(buttonOffset.dx, greaterThan(0));
      expect(buttonOffset.dy, 0);

      await tester.tap(fullscreenButton);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.fullscreen_exit), findsOne);
      expectFloatingControls(exitFullscreen);
      expect(
        tester.getCenter(exitFullscreen) - tester.getCenter(guide),
        buttonOffset,
      );
      expect(find.byType(Slider), findsNothing);
      expect(fullscreenButton, findsNothing);
      expect(tester.getSize(viewer).height, greaterThan(inlineHeight));
      expect(
        tester.widget<CharacterGraphView>(graph).snapshot,
        same(inlineSnapshot),
      );
      expect(tester.widget<FilterChip>(groups).selected, isTrue);

      final fullscreenController = controller();
      final fittedScale = fullscreenController.value.getMaxScaleOnAxis();
      final center = tester.getCenter(viewer);
      final left = await tester.startGesture(center - const Offset(20, 0));
      final right = await tester.startGesture(center + const Offset(20, 0));
      await tester.pump();
      await left.moveBy(const Offset(-60, 0));
      await right.moveBy(const Offset(60, 0));
      await tester.pump();
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
      expect(
        fullscreenController.value.getMaxScaleOnAxis(),
        greaterThan(fittedScale),
      );

      final translation = fullscreenController.value.getTranslation();
      await tester.drag(viewer, const Offset(35, 55));
      await tester.pumpAndSettle();
      expect(fullscreenController.value.getTranslation(), isNot(translation));

      await tester.tap(groups);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(groups).selected, isFalse);
      await tester.tap(exitFullscreen);
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOne);
      expect(tester.widget<FilterChip>(groups).selected, isTrue);
      expect(controller(), same(inlineController));
      expect(controller().value.storage, inlineTransform.storage);
    },
  );

  testWidgets('system back closes the full-screen graph', (tester) async {
    await pumpStoryMap(tester);
    await tester.tap(fullscreenButton);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Exit full screen'), findsOne);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(fullscreenButton, findsOne);
    expect(find.byTooltip('Exit full screen'), findsNothing);
  });

  test('graph layout is the same every time', () {
    const nodes = ['a', 'b', 'c'];
    const edges = [('a', 'b'), ('b', 'c')];
    final first = GraphLayout.compute(nodes, edges);
    final second = GraphLayout.compute(nodes, edges);

    expect(first.positions, second.positions);
    for (final position in first.positions.values) {
      expect((Offset.zero & first.size).contains(position), isTrue);
    }
  });

  group('graph lines', () {
    var nextId = 100;

    // The fixture already has c002 watches c001 from Chapter 1, and c004 is
    // revealed to be c002.
    Map<String, dynamic> relationship(
      String source,
      String label,
      String target, {
      String section = 's2',
      String assertion = 'explicit',
      String temporal = 'current',
    }) => {
      'id': 'f${nextId++}',
      'introduced_revision': section == 's1' ? 1 : 2,
      'learned_in_section_id': section,
      'legacy_id': null,
      'payload': {
        'source_id': source,
        'target_id': target,
        'label': label,
        'description': '$source $label $target',
        'assertion': assertion,
        'attributed_to_id': null,
        'temporal_context': temporal,
      },
      'evidence': <Map<String, dynamic>>[],
    };

    StorySnapshot snapshotWith(List<Map<String, dynamic>> extra) {
      final json = storyModelFixtureJson();
      final records = json['records'] as Map<String, dynamic>;
      (records['relationships'] as List).addAll(extra);
      final model = StoryModel.fromJson(json);
      return StorySnapshot(model, model.sections[1]);
    }

    List<GraphLine> linesOf(StorySnapshot snapshot) => GraphLine.merge(
      snapshot.relationships,
      canonicalId: snapshot.canonicalId,
      isNew: snapshot.isNewRecord,
    );

    GraphLine lineOf(StorySnapshot snapshot, String source, String target) =>
        linesOf(snapshot).singleWhere(
          (line) => line.sourceId == source && line.targetId == target,
        );

    List<String> textsOf(GraphLine line) => [
      for (final label in line.labels) label.text,
    ];

    test('relationships going the same way share one line', () {
      final line = lineOf(
        snapshotWith([
          relationship('c002', 'follows_closely', 'c001'),
          relationship('c002', 'fears', 'c001'),
        ]),
        'c002',
        'c001',
      );

      expect(textsOf(line), ['watches', 'follows closely', 'fears']);
    });

    test('opposite directions get a line each', () {
      final snapshot = snapshotWith([relationship('c001', 'avoids', 'c002')]);

      expect(textsOf(lineOf(snapshot, 'c002', 'c001')), ['watches']);
      expect(textsOf(lineOf(snapshot, 'c001', 'c002')), ['avoids']);
    });

    test('a revealed identity joins the line of who they really are', () {
      final line = lineOf(
        snapshotWith([relationship('c004', 'hires', 'c001')]),
        'c002',
        'c001',
      );

      expect(textsOf(line), ['watches', 'hires']);
    });

    test('a repeated relationship is listed once', () {
      final line = lineOf(
        snapshotWith([relationship('c002', 'watches', 'c001')]),
        'c002',
        'c001',
      );

      expect(textsOf(line), ['watches']);
      expect(line.labels.single.isNew, isTrue);
    });

    test('a line is new if any of its relationships is', () {
      final line = lineOf(
        snapshotWith([relationship('c002', 'fears', 'c001')]),
        'c002',
        'c001',
      );

      expect(line.isNew, isTrue);
      expect([for (final label in line.labels) label.isNew], [false, true]);
    });

    test('a line is dashed only if all of it is in the past', () {
      final allPast = lineOf(
        snapshotWith([
          relationship('c003', 'taught', 'c002', temporal: 'past'),
          relationship('c003', 'fought', 'c002', temporal: 'past'),
        ]),
        'c003',
        'c002',
      );
      expect(allPast.isPast, isTrue);
      expect(textsOf(allPast), ['taught', 'fought']);

      final mixed = lineOf(
        snapshotWith([relationship('c002', 'hated', 'c001', temporal: 'past')]),
        'c002',
        'c001',
      );
      expect(mixed.isPast, isFalse);
      expect(textsOf(mixed), ['watches', 'hated (past)']);
    });

    test('a line is faded only if none of it is stated directly', () {
      final allInferred = lineOf(
        snapshotWith([
          relationship('c003', 'knows', 'c002', assertion: 'inferred'),
          relationship('c003', 'trusts', 'c002', assertion: 'reported'),
        ]),
        'c003',
        'c002',
      );
      expect(allInferred.isInferred, isTrue);
      expect(allInferred.labels.any((label) => label.isFaded), isFalse);

      final mixed = lineOf(
        snapshotWith([
          relationship(
            'c002',
            'fears',
            'c001',
            section: 's1',
            assertion: 'inferred',
          ),
        ]),
        'c002',
        'c001',
      );
      expect(mixed.isInferred, isFalse);
      expect([for (final label in mixed.labels) label.isFaded], [false, true]);
    });

    test('a new inferred relationship is not faded', () {
      final line = lineOf(
        snapshotWith([
          relationship('c002', 'fears', 'c001', assertion: 'inferred'),
        ]),
        'c002',
        'c001',
      );

      expect(line.labels.last.isFaded, isFalse);
    });

    testWidgets('one line per direction, with every label once zoomed in', (
      tester,
    ) async {
      final snapshot = snapshotWith([
        relationship('c002', 'follows', 'c001'),
        relationship('c002', 'fears', 'c001'),
        relationship('c001', 'avoids', 'c002'),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CharacterGraphView(
              snapshot: snapshot,
              onEntityTap: (_) {},
              onGuideTap: () {},
            ),
          ),
        ),
      );

      final graph = tester.renderObject(
        find.descendant(
          of: find.byType(InteractiveViewer),
          matching: find.byType(CustomPaint),
        ),
      );
      // c002 -> c001, c001 -> c002 and c003 -> c001.
      expect(graph, paintsExactlyCountTimes(#drawLine, 3));

      // The test font is wide, so it takes more than one pinch to make room.
      final center = tester.getCenter(find.byType(InteractiveViewer));
      for (var pinch = 0; pinch < 2; pinch++) {
        final left = await tester.startGesture(center - const Offset(20, 0));
        final right = await tester.startGesture(center + const Offset(20, 0));
        await tester.pump();
        await left.moveBy(const Offset(-100, 0));
        await right.moveBy(const Offset(100, 0));
        await tester.pump();
        await left.up();
        await right.up();
        await tester.pumpAndSettle();
      }

      // Those three lines' labels, and three names.
      expect(graph, paintsExactlyCountTimes(#drawParagraph, 6));
    });
  });

  group('past where the reader has read', () {
    final latest = find.text('Known by the end of Chapter 2: The Letter');
    final earliest = find.textContaining('Known by the end of Chapter 1');
    final warning = find.text('Past where you’ve read');

    Future<void> pumpAt(WidgetTester tester, int finished) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryMapScreen(
              model: storyModelFixture(),
              finishedSections: finished,
            ),
          ),
        ),
      );
    }

    Future<void> slideToEnd(WidgetTester tester) async {
      await tester.drag(find.byType(Slider), const Offset(1000, 0));
      await tester.pumpAndSettle();
    }

    testWidgets('starts at the last section they finished', (tester) async {
      await pumpAt(tester, 1);
      expect(earliest, findsOne);
      expect(latest, findsNothing);
    });

    testWidgets('sliding past it shows nothing until they let go', (
      tester,
    ) async {
      await pumpAt(tester, 1);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(Slider)),
      );
      await gesture.moveBy(const Offset(1000, 0));
      await tester.pump();
      expect(tester.widget<Slider>(find.byType(Slider)).value, 1);
      expect(earliest, findsOne, reason: 'still the finished section');
      expect(latest, findsNothing);
      expect(warning, findsNothing);

      await gesture.up();
      await tester.pumpAndSettle();
      expect(warning, findsOne);
      expect(latest, findsNothing, reason: 'not behind the dialog either');
    });

    testWidgets('confirming shows it', (tester) async {
      await pumpAt(tester, 1);
      await slideToEnd(tester);
      expect(find.textContaining('may spoil the story'), findsOne);
      await tester.tap(find.text('Show anyway'));
      await tester.pumpAndSettle();
      expect(latest, findsOne);
    });

    testWidgets('cancelling goes back', (tester) async {
      await pumpAt(tester, 1);
      await slideToEnd(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(earliest, findsOne);
      expect(tester.widget<Slider>(find.byType(Slider)).value, 0);
    });

    testWidgets('confirmed once, it doesn\'t ask again', (tester) async {
      await pumpAt(tester, 1);
      await slideToEnd(tester);
      await tester.tap(find.text('Show anyway'));
      await tester.pumpAndSettle();

      await slideToFirstChapter(tester);
      expect(earliest, findsOne);
      await slideToEnd(tester);
      expect(warning, findsNothing);
      expect(latest, findsOne);
    });

    testWidgets('sections they finished never ask', (tester) async {
      await pumpAt(tester, 2);
      expect(latest, findsOne);
      await slideToFirstChapter(tester);
      await slideToEnd(tester);
      expect(warning, findsNothing);
    });

    testWidgets('with nothing finished, offers to show the first section', (
      tester,
    ) async {
      await pumpAt(tester, 0);
      expect(find.textContaining('Known by the end'), findsNothing);
      expect(find.byType(CharacterGraphView), findsNothing);

      await tester.tap(find.textContaining('anyway'));
      await tester.pumpAndSettle();
      expect(warning, findsOne);
      await tester.tap(find.text('Show anyway'));
      await tester.pumpAndSettle();
      expect(earliest, findsOne);
      expect(find.byType(CharacterGraphView), findsOne);
    });

    testWidgets('with nothing finished, cancelling keeps it hidden', (
      tester,
    ) async {
      await pumpAt(tester, 0);
      await tester.tap(find.textContaining('anyway'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Known by the end'), findsNothing);
    });

    testWidgets('follows the reader reading on', (tester) async {
      await pumpAt(tester, 1);
      expect(earliest, findsOne);
      await pumpAt(tester, 2);
      expect(latest, findsOne);
    });

    testWidgets('turning back takes the map back with the reader', (
      tester,
    ) async {
      await pumpAt(tester, 2);
      expect(latest, findsOne);
      await pumpAt(tester, 1);
      expect(earliest, findsOne);
      expect(latest, findsNothing);
      await slideToEnd(tester);
      expect(warning, findsOne);
    });

    testWidgets('a section they agreed to see stays agreed', (tester) async {
      await pumpAt(tester, 1);
      await slideToEnd(tester);
      await tester.tap(find.text('Show anyway'));
      await tester.pumpAndSettle();
      expect(latest, findsOne);
      await pumpAt(tester, 1);
      expect(latest, findsOne);
      await slideToFirstChapter(tester);
      await slideToEnd(tester);
      expect(warning, findsNothing);
    });

    group('partway through a section', () {
      final soFar = find.text('Known so far in Chapter 2: The Letter');
      final wholeChapter = find.widgetWithText(FilterChip, 'Whole chapter');

      Future<void> pumpPartway(
        WidgetTester tester,
        Set<String> hidden, {
        int finished = 1,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StoryMapScreen(
                model: storyModelFixture(),
                finishedSections: finished,
                hiddenInNext: hidden,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> switchToWhole(WidgetTester tester) async {
        await tester.tap(wholeChapter);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Show anyway'));
        await tester.pumpAndSettle();
      }

      testWidgets('shows only what has been reached', (tester) async {
        await pumpPartway(tester, {'f004', 'f012', 'f014'});
        expect(soFar, findsOne);
        // Elian's name, learned in chapter 2, is still ahead of the reader.
        expect(find.textContaining('Elian'), findsNothing);
      });

      testWidgets('showing the whole chapter asks first', (tester) async {
        await pumpPartway(tester, {'f004'});
        await tester.tap(wholeChapter);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('The rest of Chapter 2: The Letter'),
          findsOne,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(soFar, findsOne);
        expect(tester.widget<FilterChip>(wholeChapter).selected, isFalse);

        await switchToWhole(tester);
        expect(latest, findsOne);
        expect(soFar, findsNothing);
        expect(tester.widget<FilterChip>(wholeChapter).selected, isTrue);
      });

      testWidgets('can go back to what has been read, without asking', (
        tester,
      ) async {
        await pumpPartway(tester, {'f004', 'f012', 'f014'});
        await switchToWhole(tester);
        await tester.tap(wholeChapter);
        await tester.pumpAndSettle();

        expect(warning, findsNothing);
        expect(soFar, findsOne);
        expect(tester.widget<FilterChip>(wholeChapter).selected, isFalse);
      });

      testWidgets('stays on while reading on in that section', (tester) async {
        await pumpPartway(tester, {'f004'});
        await switchToWhole(tester);
        await pumpPartway(tester, const {});
        expect(latest, findsOne);
      });

      testWidgets('doesn\'t carry over to the next section', (tester) async {
        await pumpPartway(tester, const {'f001'}, finished: 0);
        await switchToWhole(tester);
        expect(earliest, findsOne);

        await pumpPartway(tester, {'f004'});
        expect(soFar, findsOne);
        expect(tester.widget<FilterChip>(wholeChapter).selected, isFalse);
      });

      testWidgets('agreeing to a later section leaves this one partial', (
        tester,
      ) async {
        await pumpPartway(tester, const {'f001'}, finished: 0);
        await slideToEnd(tester);
        await tester.tap(find.text('Show anyway'));
        await tester.pumpAndSettle();
        expect(latest, findsOne);

        await slideToFirstChapter(tester);
        expect(find.text('Known so far in Chapter 1: Arrival'), findsOne);
      });

      testWidgets('there is no Whole chapter chip on a finished section', (
        tester,
      ) async {
        await pumpPartway(tester, {'f004'});
        await slideToFirstChapter(tester);
        expect(earliest, findsOne);
        expect(wholeChapter, findsNothing);
      });

      testWidgets('follows the reader on as they read', (tester) async {
        await pumpPartway(tester, {'f004'});
        await pumpAt(tester, 2);
        await tester.pumpAndSettle();
        expect(latest, findsOne);
        expect(soFar, findsNothing);
      });
    });

    Future<void> pumpGrowing(
      WidgetTester tester, {
      required bool complete,
      required int? finished,
    }) async {
      final json = storyModelFixtureJson();
      if (!complete) {
        (json['processed_sections'] as List).removeWhere(
          (section) => (section as Map)['section_id'] == 's2',
        );
        final records = json['records'] as Map;
        for (final list in records.values) {
          (list as List).removeWhere(
            (record) => (record as Map)['learned_in_section_id'] == 's2',
          );
        }
        json['transitions'] = <Object>[];
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryMapScreen(
              model: StoryModel.fromJson(json),
              finishedSections: finished,
            ),
          ),
        ),
      );
    }

    testWidgets('a section added past the reader doesn\'t show by itself', (
      tester,
    ) async {
      await pumpGrowing(tester, complete: false, finished: 1);
      expect(earliest, findsOne);
      await pumpGrowing(tester, complete: true, finished: 1);
      expect(earliest, findsOne);
      expect(latest, findsNothing);
      await slideToEnd(tester);
      expect(warning, findsOne);
    });

    testWidgets('a section added that they have read does', (tester) async {
      await pumpGrowing(tester, complete: false, finished: 2);
      expect(earliest, findsOne);
      await pumpGrowing(tester, complete: true, finished: 2);
      expect(latest, findsOne);
    });
  });

  test('a section remembers whether its quotes were checked', () {
    StorySection parse(Map<String, dynamic> extra) => StorySection.fromJson({
      'section_id': 's',
      'section_order': 1,
      'chapter_number': null,
      'title': 'S',
      ...extra,
    });
    expect(parse(const {}).quotesChecked, isTrue);
    expect(parse(const {'quotes_checked': false}).quotesChecked, isFalse);
    expect(parse(const {'href': 'a.xhtml'}).href, 'a.xhtml');
  });
}
