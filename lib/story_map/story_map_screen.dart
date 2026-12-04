import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../story_model/story_model.dart';
import '../story_model/story_snapshot.dart';
import '../theme/loremark_theme.dart';
import 'chapter_digest_view.dart';
import 'character_card_view.dart';
import 'character_graph_view.dart';
import 'character_list_view.dart';
import 'graph_guide_sheet.dart';
import 'label_guide_sheet.dart';

enum _StoryMapTab {
  graph('Graph'),
  characters('Characters'),
  chapter('Overview');

  const _StoryMapTab(this.label);

  final String label;
}

/// The story as known at a chapter the reader picks.
///
/// Updating isn't tied to how far the reader has got, so the map can hold
/// sections they haven't read. It starts at where they are, down to the paragraph
/// in a section they are partway through, and asks before showing anything past
/// that. It follows them back when they turn back. The slider moves freely, but
/// past that point what's shown stays put until the reader lets go and confirms.
class StoryMapScreen extends StatefulWidget {
  const StoryMapScreen({
    super.key,
    required this.model,
    this.finishedSections,
    this.hiddenInNext,
    this.actions,
    this.updateHint,
    this.keepTimelineOpen = false,
  });

  final StoryModel model;

  /// How many of the model's sections, counted from the first, the reader has
  /// finished. Null shows every section without asking.
  final int? finishedSections;

  /// If the reader is partway through the section after those, what of it they
  /// haven't reached: see [StoryReadingProgress.hiddenInNext].
  final Set<String>? hiddenInNext;

  final Widget? actions;
  final String? updateHint;

  /// Keeps the chapter controls visible alongside a running update or result.
  final bool keepTimelineOpen;

  @override
  State<StoryMapScreen> createState() => _StoryMapScreenState();
}

class _StoryMapScreenState extends State<StoryMapScreen> {
  /// Sections the reader agreed to see past where they are. They aren't asked
  /// again while this screen lasts.
  int _confirmedSections = 0;

  /// The section being read, if the reader has switched to seeing all of it.
  /// Kept by ID, so that it doesn't carry over to the next section they start.
  String? _wholeSectionId;

  /// The section shown, or -1 if the reader hasn't finished any.
  late int _sectionIndex = _shownSections(widget) - 1;
  late StorySnapshot? _snapshot = _snapshotAt(_sectionIndex);
  _StoryMapTab _tab = _StoryMapTab.graph;
  bool _timelineCollapsed = false;

  /// Where the slider is while it is past what may be shown.
  int? _pendingIndex;

  /// Where the current drag began, to go back to if the reader says no.
  int? _dragStartIndex;

  int _shownSections(StoryMapScreen screen) {
    final total = screen.model.sections.length;
    final reached = screen.finishedSections == null
        ? total
        : screen.finishedSections! + (screen.hiddenInNext == null ? 0 : 1);
    return max(_confirmedSections, reached).clamp(0, total);
  }

  /// Whether the section at [index] is the one the reader is partway through.
  bool _isBeingRead(int index) =>
      widget.hiddenInNext != null && index == widget.finishedSections;

  /// Whether only the part of the section at [index] that has been read shows.
  bool _isPartial(int index) =>
      _isBeingRead(index) && widget.model.sections[index].id != _wholeSectionId;

  StorySnapshot? _snapshotAt(int index) => index < 0
      ? null
      : StorySnapshot(
          widget.model,
          widget.model.sections[index],
          hidden: _isPartial(index) ? widget.hiddenInNext! : const {},
        );

  @override
  void didUpdateWidget(StoryMapScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.keepTimelineOpen) _timelineCollapsed = false;
    final oldShown = _shownSections(oldWidget);
    final shown = _shownSections(widget);
    // Someone at the newest section they may see stays at the newest, and
    // nothing stays showing that they have turned back from.
    if (_sectionIndex == oldShown - 1 || _sectionIndex >= shown) {
      _sectionIndex = shown - 1;
    }
    _snapshot = _snapshotAt(_sectionIndex);
  }

  void _selectSection(int index) {
    if (index == _sectionIndex) return;
    setState(() {
      _sectionIndex = index;
      _snapshot = _snapshotAt(index);
    });
  }

  void _slideTo(int index) {
    if (index < _shownSections(widget)) {
      setState(() => _pendingIndex = null);
      _selectSection(index);
    } else {
      setState(() => _pendingIndex = index);
    }
  }

  void _slideEnded(int index) {
    if (index >= _shownSections(widget)) _confirmShowing(index);
  }

  Future<void> _confirmShowing(int index) async {
    final section = widget.model.sections[index];
    final partial = _isPartial(index);
    final what = partial ? 'The rest of ${section.title}' : section.title;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Past where you’ve read'),
        content: Text(
          '$what is past your reading position, so showing it may spoil the '
          'story.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Show anyway'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _pendingIndex = null);
    if (confirmed == true) {
      setState(() {
        if (partial) {
          _wholeSectionId = section.id;
        } else {
          _confirmedSections = index + 1;
        }
        _sectionIndex = index;
        _snapshot = _snapshotAt(index);
      });
    } else {
      _selectSection(_dragStartIndex ?? _sectionIndex);
    }
  }

  /// Turning the whole chapter on asks first; going back to what has been read
  /// can't spoil anything, so it doesn't.
  void _setWholeChapter(bool whole) {
    if (whole) {
      _dragStartIndex = _sectionIndex;
      _confirmShowing(_sectionIndex);
    } else {
      setState(() {
        _wholeSectionId = null;
        _snapshot = _snapshotAt(_sectionIndex);
      });
    }
  }

  void _openCard(String entityId) =>
      showCharacterCard(context, _snapshot!, entityId);

  void _openFullscreenGraph(StorySnapshot snapshot, GraphFilters filters) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            title: Text(
              snapshot.section.title,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          body: SafeArea(
            top: false,
            child: CharacterGraphView(
              snapshot: snapshot,
              initialFilters: filters,
              isFullscreen: true,
              onEntityTap: (id) => showCharacterCard(context, snapshot, id),
              onGuideTap: () =>
                  showGraphGuide(context, sectionLabel: snapshot.section.label),
              onFullscreenToggle: (_) => Navigator.of(context).pop(),
            ),
          ),
        ),
      ),
    );
  }

  bool _onListScroll(UserScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical ||
        widget.keepTimelineOpen) {
      return false;
    }
    final collapsed = switch (notification.direction) {
      ScrollDirection.reverse when notification.metrics.maxScrollExtent > 0 =>
        true,
      ScrollDirection.forward => false,
      _ => _timelineCollapsed,
    };
    if (collapsed != _timelineCollapsed) {
      setState(() => _timelineCollapsed = collapsed);
    }
    return false;
  }

  Widget _timeline(BuildContext context, List<StorySection> sections) {
    final theme = Theme.of(context);
    final snapshot = _snapshot;
    final sliderIndex = _pendingIndex ?? max(_sectionIndex, 0);
    final knownThrough = snapshot == null
        ? 'You haven’t finished any of these sections yet.'
        : _isPartial(_sectionIndex)
        ? 'Known so far in ${snapshot.section.title}'
        : 'Known by the end of ${snapshot.section.title}';
    final wholeChapter = _isBeingRead(_sectionIndex)
        ? FilterChip(
            label: const Text('Whole chapter'),
            selected: !_isPartial(_sectionIndex),
            onSelected: _setWholeChapter,
            showCheckmark: true,
            labelStyle: theme.textTheme.labelSmall,
            visualDensity: VisualDensity.compact,
          )
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Tooltip(
                    message: knownThrough,
                    excludeFromSemantics: true,
                    child: Text(
                      knownThrough,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.actions case final actions?) ...[
                const SizedBox(width: 8),
                actions,
              ],
            ],
          ),
          if (widget.updateHint case final hint?)
            Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 4),
              child: Text(
                hint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (sections.length > 1)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          trackShape: const RoundedRectSliderTrackShape(),
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 14,
                          ),
                          tickMarkShape: SliderTickMarkShape.noTickMark,
                          activeTrackColor: LoremarkColors.gold,
                          inactiveTrackColor: LoremarkColors.line,
                          thumbColor: LoremarkColors.olive,
                        ),
                        child: Slider(
                          value: sliderIndex.toDouble(),
                          max: (sections.length - 1).toDouble(),
                          divisions: sections.length - 1,
                          label: sections[sliderIndex].label,
                          semanticFormatterCallback: (value) =>
                              '${value.round() + 1} of ${sections.length}',
                          onChangeStart: (_) => _dragStartIndex = _sectionIndex,
                          onChanged: (value) => _slideTo(value.round()),
                          onChangeEnd: (value) => _slideEnded(value.round()),
                        ),
                      ),
                    ),
                  ),
                  if (wholeChapter != null) ...[
                    const SizedBox(width: 4),
                    wholeChapter,
                  ],
                ],
              ),
            )
          else if (wholeChapter != null)
            Align(alignment: Alignment.centerRight, child: wholeChapter),
        ],
      ),
    );
  }

  Widget _segments(BuildContext context) {
    final labelStyle = Theme.of(context).textTheme.labelLarge;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: LoremarkColors.panel,
          shape: StadiumBorder(side: BorderSide(color: LoremarkColors.line)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Row(
            children: [
              for (final tab in _StoryMapTab.values)
                Expanded(
                  child: Semantics(
                    selected: tab == _tab,
                    button: true,
                    child: Material(
                      color: tab == _tab
                          ? LoremarkColors.card
                          : Colors.transparent,
                      elevation: tab == _tab ? 1 : 0,
                      shadowColor: LoremarkColors.ink.withValues(alpha: 0.22),
                      shape: const StadiumBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => setState(() {
                          _tab = tab;
                          _timelineCollapsed = false;
                        }),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 36),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 4,
                              ),
                              child: Text(
                                tab.label,
                                textAlign: TextAlign.center,
                                style: labelStyle?.copyWith(
                                  color: tab == _tab
                                      ? LoremarkColors.olive
                                      : LoremarkColors.readerText,
                                  fontWeight: tab == _tab
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sections = widget.model.sections;
    if (sections.isEmpty) {
      return const Center(child: Text('No chapters processed yet.'));
    }
    final snapshot = _snapshot;
    final timeline = _timeline(context, sections);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_tab == _StoryMapTab.graph || snapshot == null)
          timeline
        else
          ClipRect(
            child: AnimatedAlign(
              alignment: Alignment.bottomCenter,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              heightFactor: _timelineCollapsed ? 0 : 1,
              child: ExcludeSemantics(
                excluding: _timelineCollapsed,
                child: ExcludeFocus(
                  excluding: _timelineCollapsed,
                  child: IgnorePointer(
                    ignoring: _timelineCollapsed,
                    child: timeline,
                  ),
                ),
              ),
            ),
          ),
        if (snapshot == null)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 10,
                    ),
                  ),
                  onPressed: () {
                    _dragStartIndex = _sectionIndex;
                    _confirmShowing(0);
                  },
                  child: Text(
                    'Show ${sections.first.label} anyway',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          )
        else ...[
          _segments(context),
          Expanded(
            child: NotificationListener<UserScrollNotification>(
              onNotification: _onListScroll,
              child: switch (_tab) {
                _StoryMapTab.graph => CharacterGraphView(
                  snapshot: snapshot,
                  onEntityTap: _openCard,
                  onGuideTap: () => showGraphGuide(
                    context,
                    sectionLabel: snapshot.section.label,
                  ),
                  onFullscreenToggle: (filters) =>
                      _openFullscreenGraph(snapshot, filters),
                ),
                _StoryMapTab.characters => CharacterListView(
                  snapshot: snapshot,
                  onEntityTap: _openCard,
                ),
                _StoryMapTab.chapter => ChapterDigestView(
                  snapshot: snapshot,
                  onEntityTap: _openCard,
                  onGuideTap: () => showLabelGuide(context),
                ),
              },
            ),
          ),
        ],
      ],
    );
  }
}
