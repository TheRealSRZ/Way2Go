import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../android/local_network.dart';
import '../l10n.dart';
import '../state/ready_files.dart';
import '../state/settings.dart';
import '../widgets/common.dart';
import 'guide_pages.dart';

/// Opens the guide again, from the settings or the home screen.
Future<void> openGuide(BuildContext context) => Navigator.of(context).push(
  MaterialPageRoute<void>(builder: (_) => const GuideScreen(firstRun: false)),
);

/// Opens the guide over the home screen once on a new install.
///
/// Whatever the user is already doing goes first: an offer is answered before the guide opens
/// (or covers it when it arrives later), and files shared or dropped put the guide away. In
/// that case it opens the next time Way2Go starts, because the user has not finished it.
class GuideOnFirstStart extends ConsumerStatefulWidget {
  const GuideOnFirstStart({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<GuideOnFirstStart> createState() => _GuideOnFirstStartState();
}

class _GuideOnFirstStartState extends ConsumerState<GuideOnFirstStart> {
  Route<void>? _route;

  /// Whether the guide had its turn in this run, so it never opens by itself twice.
  bool _hadItsTurn = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Runs again when the home screen comes back to the front, for example once an offer
    // that was there before the guide is answered.
    if (_hadItsTurn || !(ModalRoute.isCurrentOf(context) ?? true)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  void _open() {
    if (!mounted || _hadItsTurn) return;
    if (ref.read(settingsProvider).guideSeen) {
      _hadItsTurn = true;
      return;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _hadItsTurn = true;
    // Way2Go was opened to send these; do not get in the way.
    if (ref.read(readyFilesProvider) != null) return;
    final route = MaterialPageRoute<void>(
      builder: (_) => const GuideScreen(firstRun: true),
    );
    _route = route;
    unawaited(Navigator.of(context).push(route));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ReadyFiles?>(readyFilesProvider, (_, next) {
      final route = _route;
      if (next == null || route == null) return;
      // On top, HandoffWatcher closes it. Below an offer it would stay, and then hide the
      // files once the offer is answered.
      if (route.isActive && !route.isCurrent) {
        Navigator.of(context).removeRoute(route);
      }
    });
    return widget.child;
  }
}

/// A few short pages on how to connect, compare codes and send.
///
/// Leaving it in any way, except when files or an offer interrupt it, counts as seen. It only
/// explains and changes nothing. After the first run, Android 17 and newer ask for the permission
/// that everything else needs: the user has just read why.
class GuideScreen extends ConsumerStatefulWidget {
  const GuideScreen({required this.firstRun, super.key});

  /// Whether it opened by itself, rather than from the settings or the home screen.
  final bool firstRun;

  @override
  ConsumerState<GuideScreen> createState() => _GuideScreenState();
}

class _GuideScreenState extends ConsumerState<GuideScreen> {
  static const _allPages = GuidePage.values;

  final _pages = PageController();
  final _scrolls = [for (final _ in _allPages) ScrollController()];
  final _pagesFocus = FocusNode(
    debugLabel: 'Guide pages',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _nextFocus = FocusNode(debugLabel: 'Guide next');
  int _page = 0;

  bool get _isLast => _page == _allPages.length - 1;

  @override
  void dispose() {
    _pages.dispose();
    for (final scroll in _scrolls) {
      scroll.dispose();
    }
    _pagesFocus.dispose();
    _nextFocus.dispose();
    super.dispose();
  }

  void _leave() {
    unawaited(ref.read(settingsProvider.notifier).markGuideSeen());
    if (widget.firstRun) {
      unawaited(ref.read(localNetworkProvider.notifier).ask());
    }
    Navigator.of(context).pop();
  }

  void _go(int page) {
    if (page < 0 || page >= _allPages.length) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(page);
    } else {
      unawaited(
        _pages.animateToPage(
          page,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  void _onPageChanged(int page) {
    // Back goes away on the first page, and a button on the page left goes with it. Keep the
    // keyboard focus on something, or the keys below would stop working.
    if (page == 0 || _pagesFocus.hasFocus) _nextFocus.requestFocus();
    setState(() => _page = page);
  }

  /// Reads on down a page that does not fit, for keyboards.
  void _scrollBy(double distance) {
    final scroll = _scrolls[_page];
    if (!scroll.hasClients) return;
    final position = scroll.position;
    scroll.jumpTo(
      (position.pixels + distance).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // The back button and gesture go back a page first.
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) return;
      if (_page > 0) {
        _go(_page - 1);
      } else {
        _leave();
      }
    },
    child: CallbackShortcuts(
      // Enter is not here: it presses the button that has the focus, which is Next at first.
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _go(_page + 1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _go(_page - 1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _scrollBy(80),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _scrollBy(-80),
        const SingleActivator(LogicalKeyboardKey.escape): _leave,
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          // Shrinks rather than being cut off next to Skip in large text.
          title: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(context.l10n.howWay2GoWorks),
          ),
          actions: [
            TextButton(onPressed: _leave, child: Text(context.l10n.guideSkip)),
            const SizedBox(width: 8),
          ],
        ),
        body: Focus(
          focusNode: _pagesFocus,
          child: PageView.builder(
            controller: _pages,
            onPageChanged: _onPageChanged,
            itemCount: _allPages.length,
            itemBuilder: (context, index) => SingleChildScrollView(
              controller: _scrolls[index],
              padding: const EdgeInsets.all(16),
              child: Readable(child: GuidePageView(page: _allPages[index])),
            ),
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _PageIndicator(page: _page, count: _allPages.length),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (_page > 0) ...[
                        TextButton(
                          onPressed: () => _go(_page - 1),
                          child: Text(context.l10n.guideBack),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: FilledButton(
                          key: const Key('guide-next'),
                          focusNode: _nextFocus,
                          autofocus: true,
                          onPressed: _isLast ? _leave : () => _go(_page + 1),
                          child: Text(
                            !_isLast
                                ? context.l10n.guideNext
                                : widget.firstRun
                                ? context.l10n.guideStart
                                : context.l10n.done,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// Dots for the pages. Screen readers hear the page number instead, also when it changes.
class _PageIndicator extends StatelessWidget {
  const _PageIndicator({required this.page, required this.count});

  final int page;
  final int count;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      label: context.l10n.guidePage(page + 1, count),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < count; i++)
            Container(
              width: i == page ? 24 : 8,
              height: 8,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: i == page ? colors.primary : colors.outline,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
        ],
      ),
    );
  }
}
