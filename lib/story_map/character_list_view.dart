import 'package:flutter/material.dart';

import '../story_model/story_model.dart';
import '../story_model/story_snapshot.dart';
import '../theme/loremark_theme.dart';

/// Searchable list of the characters the reader has met (UC4 1a).
class CharacterListView extends StatefulWidget {
  const CharacterListView({
    super.key,
    required this.snapshot,
    required this.onEntityTap,
  });

  final StorySnapshot snapshot;
  final ValueChanged<String> onEntityTap;

  @override
  State<CharacterListView> createState() => _CharacterListViewState();
}

class _CharacterListViewState extends State<CharacterListView> {
  String _query = '';

  bool _matches(String entityId) {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return true;
    final snapshot = widget.snapshot;
    return [
      snapshot.displayName(entityId),
      ...snapshot.aliasesOf(entityId),
    ].any((name) => name.toLowerCase().contains(query));
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    final characters = [
      for (final entity in snapshot.knownEntities)
        if (entity.kind == EntityKind.character && _matches(entity.id)) entity,
    ];
    final theme = Theme.of(context);

    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide.none,
    );

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, size: 19),
                prefixIconConstraints: const BoxConstraints(minWidth: 40),
                hintText: 'Search characters you have met',
                isDense: true,
                filled: true,
                fillColor: LoremarkColors.panel,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: border,
                enabledBorder: border,
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
        ),
        if (characters.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  _query.isEmpty
                      ? 'No characters introduced yet.'
                      : 'No character you have met matches “$_query”.',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            sliver: SliverList.separated(
              itemCount: characters.length,
              separatorBuilder: (context, index) => const Divider(
                height: 1,
                thickness: 1,
                color: LoremarkColors.line,
              ),
              itemBuilder: (context, index) {
                final id = characters[index].id;
                final details = snapshot
                    .attributesOf(id)
                    .take(2)
                    .map((record) => record.payload.value);
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  dense: true,
                  minVerticalPadding: 6,
                  title: Text(
                    snapshot.displayName(id),
                    style: theme.textTheme.titleSmall,
                  ),
                  subtitle: Text(
                    [
                      snapshot.firstSeenSection(id).label,
                      ...details,
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: snapshot.isNewEntity(id)
                      ? DecoratedBox(
                          decoration: ShapeDecoration(
                            color: LoremarkColors.olive.withValues(alpha: 0.12),
                            shape: const StadiumBorder(),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            child: Text(
                              'New',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: LoremarkColors.olive,
                              ),
                            ),
                          ),
                        )
                      : null,
                  onTap: () => widget.onEntityTap(id),
                );
              },
            ),
          ),
      ],
    );
  }
}
