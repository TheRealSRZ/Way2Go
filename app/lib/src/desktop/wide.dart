/// What the pages for wide Windows windows are made of. Phones, tablets and narrow windows keep one
/// column.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../text_tools.dart';
import '../widgets/common.dart';
import 'desktop_shell.dart';

/// Space between cards, and around them.
const wideGap = 16.0;

/// How many columns a page has room for: 1, 2 or 3. Always 1 where there is no desktop.
///
/// Larger text needs wider columns, so it counts against the width of the window.
int desktopColumns(BuildContext context, WidgetRef ref) {
  if (ref.watch(desktopShellProvider) == null) return 1;
  final width =
      MediaQuery.sizeOf(context).width /
      MediaQuery.textScalerOf(context).scale(1);
  return width >= 1200
      ? 3
      : width >= 900
      ? 2
      : 1;
}

/// [size] made larger with the text, for columns and rows of a fixed size.
double withText(BuildContext context, double size) =>
    MediaQuery.textScalerOf(context).scale(size);

/// Puts cards edge to edge with the columns they are in, instead of a little inside them.
class FlushCards extends StatelessWidget {
  const FlushCards({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        cardTheme: theme.cardTheme.copyWith(margin: EdgeInsets.zero),
      ),
      child: child,
    );
  }
}

/// Fills what the slivers before it leave free of the window, and takes more if its child needs it.
///
/// Unlike [SliverFillRemaining], this does not ask the child for its height before laying it out,
/// which list tiles answer a little wrong.
class SliverFillAtLeast extends SingleChildRenderObjectWidget {
  const SliverFillAtLeast({required Widget super.child, super.key});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSliverFillAtLeast();
}

class _RenderSliverFillAtLeast extends RenderSliverSingleBoxAdapter {
  @override
  void performLayout() {
    final constraints = this.constraints;
    final child = this.child!
      ..layout(
        constraints.asBoxConstraints(
          minExtent: max(
            0,
            constraints.viewportMainAxisExtent -
                constraints.precedingScrollExtent,
          ),
        ),
        parentUsesSize: true,
      );
    final height = child.size.height;
    final painted = calculatePaintOffset(constraints, from: 0, to: height);
    geometry = SliverGeometry(
      scrollExtent: height,
      paintExtent: painted,
      cacheExtent: calculateCacheOffset(constraints, from: 0, to: height),
      maxPaintExtent: height,
      hitTestExtent: painted,
      hasVisualOverflow:
          height > constraints.remainingPaintExtent ||
          constraints.scrollOffset > 0,
    );
    setChildParentData(child, constraints, geometry!);
  }
}

/// Columns of equal width that scroll together, if they do not fit the window.
class WideColumns extends StatelessWidget {
  const WideColumns({required this.columns, super.key});

  /// The cards of each column, from top to bottom.
  final List<List<Widget>> columns;

  /// `cards` handed out over `count` columns, row by row.
  static List<List<Widget>> deal(int count, List<Widget> cards) => [
    for (var c = 0; c < count; c++)
      [for (var i = c; i < cards.length; i += count) cards[i]],
  ];

  @override
  Widget build(BuildContext context) => FlushCards(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(wideGap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: wideGap,
        children: [
          for (final cards in columns)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: wideGap,
                children: cards,
              ),
            ),
        ],
      ),
    ),
  );
}

/// A page about a transfer: where it stands, and below that its files. On a wide window the files
/// have a card of their own beside it, so that both are in sight.
class TransferLayout extends ConsumerWidget {
  const TransferLayout({
    required this.header,
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    this.alone = false,
    super.key,
  });

  /// Where the transfer stands, and what there is to decide.
  final Widget header;

  /// What the files are, above their list.
  final String? title;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// Whether there are no files and never will be, as for text.
  final bool alone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = this.title;
    if (alone || desktopColumns(context, ref) == 1) {
      return Readable(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          // Builds only the files on screen, however many there are.
          itemCount: 1 + itemCount,
          itemBuilder: (context, i) => i > 0
              ? itemBuilder(context, i - 1)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: 16),
                    if (title != null)
                      Text(
                        title,
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                  ],
                ),
        ),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 2,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(wideGap),
            child: Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(wideGap),
                child: header,
              ),
            ),
          ),
        ),
        Expanded(
          flex: 3,
          child: Card(
            margin: const EdgeInsets.fromLTRB(0, wideGap, wideGap, wideGap),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: PanelHeading(title),
                  ),
                Expanded(
                  child: ListView.builder(
                    itemCount: itemCount,
                    itemBuilder: itemBuilder,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The heading of a card. In the colour of the text: the brighter one is for what can be clicked.
class PanelHeading extends StatelessWidget {
  const PanelHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      header: true,
      child: Text(text, style: theme.textTheme.titleSmall),
    );
  }
}

/// A card with a heading and facts below it.
class Panel extends StatelessWidget {
  const Panel({required this.title, required this.children, super.key});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [PanelHeading(title), ...children],
      ),
    ),
  );
}

/// One fact: what it is on the left, and what it says on the right.
class Fact extends StatelessWidget {
  const Fact({
    required this.label,
    required this.value,
    this.detail,
    this.icon,
    this.copy,
    this.problem = false,
    super.key,
  });

  final String label;
  final String value;

  /// More about the value, below it.
  final String? detail;

  /// Before the value, for one that is good or bad.
  final IconData? icon;

  /// What the button beside the value copies. Without it there is no button.
  final String? copy;

  /// Whether the value is something to look into.
  final bool problem;

  static const buttonHeight = 24.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final small = theme.textTheme.bodySmall;
    final style = problem ? small?.copyWith(color: colors.error) : small;
    // Puts the first line of text level with the middle of the button.
    final top = copy == null ? 0.0 : (buttonHeight - 16) / 2;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: withText(context, 112),
          child: Padding(
            padding: EdgeInsets.only(top: top, right: 12),
            child: Text(
              label,
              style: small?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
        ),
        if (icon != null)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Icon(
              icon,
              size: withText(context, 16),
              color: problem ? colors.error : colors.primary,
            ),
          ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: top),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (copy == null)
                  Text(value, style: style)
                else
                  SelectableText(value, style: style),
                if (detail != null)
                  Text(
                    detail!,
                    style: small?.copyWith(color: colors.onSurfaceVariant),
                  ),
              ],
            ),
          ),
        ),
        if (copy case final text?) CopyIconButton(text: text),
      ],
    );
  }
}

/// A small button that copies `text`, and shows for a moment that it did.
class CopyIconButton extends ConsumerStatefulWidget {
  const CopyIconButton({required this.text, super.key});

  final String text;

  @override
  ConsumerState<CopyIconButton> createState() => _CopyIconButtonState();
}

class _CopyIconButtonState extends ConsumerState<CopyIconButton> {
  Timer? _copied;

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await ref.read(textToolsProvider).copy(widget.text);
    if (!mounted) return;
    _copied?.cancel();
    setState(() {
      _copied = Timer(
        const Duration(seconds: 2),
        () => setState(() => _copied = null),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final copied = _copied != null;
    return Semantics(
      liveRegion: copied,
      child: IconButton(
        tooltip: copied ? l10n.textCopied : l10n.copyValue(widget.text),
        icon: Icon(copied ? Icons.check : Icons.copy),
        // Made for a mouse, and hardly higher than the line of text beside it.
        iconSize: 16,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(
          width: 32,
          height: Fact.buttonHeight,
        ),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: _copy,
      ),
    );
  }
}
