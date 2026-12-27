import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../android/local_network.dart';
import '../brand.dart';
import '../desktop/wide.dart';
import '../format.dart';
import '../l10n.dart';
import '../network_help.dart';
import '../rust/api/browser_share.dart';
import '../rust/api/types.dart';
import '../send_flow.dart';
import '../state/browser_share.dart';
import '../state/ready_files.dart';
import '../widgets/common.dart';

const _routeName = 'browser-share';

/// Whether `route` is the screen of a page that is open. Leaving that screen closes the page, so
/// only the user does.
bool keepsBrowserShare(WidgetRef ref, Route<dynamic> route) =>
    route.settings.name == _routeName &&
    (ref.read(browserShareProvider)?.isOpen ?? false);

/// Takes the files that were shared to or dropped on Way2Go, or else asks for some, and opens a
/// page where browsers can download them. The page is there for as long as its screen is.
///
Future<void> shareWithBrowser(BuildContext context, WidgetRef ref) async {
  // Without Android's permission no browser could open the page. Whoever says no still gets to the
  // screen, which explains it.
  await ref.read(localNetworkProvider.notifier).ask();
  if (!context.mounted) return;
  final handedOver = ref.read(readyFilesProvider.notifier).take();
  final paths =
      handedOver?.paths ?? await ref.read(pathPickerProvider)(context);
  if (paths == null || !context.mounted) return;
  final share = ref.read(browserShareProvider.notifier);
  unawaited(share.start(paths, shareId: handedOver?.shareId));
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: _routeName),
      builder: (_) => const BrowserShareScreen(),
    ),
  );
  share.stop();
}

/// The way to [BrowserShareScreen], for below the list of devices.
///
/// Closed while text waits for a device: browsers only get files.
class BrowserShareTile extends ConsumerStatefulWidget {
  const BrowserShareTile({super.key});

  @override
  ConsumerState<BrowserShareTile> createState() => _BrowserShareTileState();
}

class _BrowserShareTileState extends ConsumerState<BrowserShareTile> {
  /// From the tap until its screen is closed, so that a second tap does not open another.
  bool _sharing = false;

  Future<void> _share() async {
    if (_sharing) return;
    _sharing = true;
    try {
      await shareWithBrowser(context, ref);
    } finally {
      _sharing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final (preparing, text) = ref.watch(
      readyFilesProvider.select(
        (files) => (files?.isPreparing ?? false, files?.text != null),
      ),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: const Key('browser-share'),
        enabled: !preparing && !text,
        leading: const Icon(Icons.language),
        title: Text(context.l10n.browserShareTile),
        subtitle: Text(
          text
              ? context.l10n.browserFilesOnly
              : context.l10n.browserShareTileBody,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: _share,
      ),
    );
  }
}

/// How to open the page with the files in a browser, and who does.
class BrowserShareScreen extends ConsumerStatefulWidget {
  const BrowserShareScreen({super.key});

  @override
  ConsumerState<BrowserShareScreen> createState() => _BrowserShareScreenState();
}

class _BrowserShareScreenState extends ConsumerState<BrowserShareScreen> {
  /// The address the user picked, if there are several.
  BrowserShareLink? _picked;
  NetworkStatus? _status;
  Timer? _recheck;
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    unawaited(_readNetwork());
    _recheck = Timer.periodic(networkRecheckInterval, (_) => _look());
    // Coming back from the Wi-Fi or hotspot settings, or from the firewall's.
    _lifecycle = AppLifecycleListener(onResume: _look);
  }

  @override
  void dispose() {
    _recheck?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  void _look() {
    ref.read(browserShareProvider.notifier).refreshLinks();
    unawaited(_readNetwork());
  }

  Future<void> _readNetwork() async {
    NetworkStatus? status;
    try {
      status = await ref.read(networkStatusReaderProvider)();
    } on Object {
      // Only a hint: the page works without it.
    }
    if (mounted && status != _status) setState(() => _status = status);
  }

  /// Leaves, which closes the page. Asks first if that would break off a download.
  Future<void> _leave() async {
    final navigator = Navigator.of(context);
    if (ref.read(browserShareProvider)?.isDownloading ?? false) {
      final l10n = context.l10n;
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.browserLeaveTitle),
          content: Text(l10n.browserLeaveBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.keepSharing),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.stopSharing),
            ),
          ],
        ),
      );
      if (sure != true || !mounted) return;
    }
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final share = ref.watch(browserShareProvider);
    final downloading = share?.isDownloading ?? false;
    return PopScope(
      canPop: !downloading,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) unawaited(_leave());
      },
      child: Scaffold(
        appBar: AppBar(
          title: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(l10n.browserShareTitle),
          ),
        ),
        body: Readable(
          maxWidth: _wide ? double.infinity : 640,
          child: switch (share?.phase) {
            // Null once the page is closed, while this screen slides away.
            null => const SizedBox.shrink(),
            BrowserSharePhase.starting => const _Starting(),
            BrowserSharePhase.open => _open(share!),
            BrowserSharePhase.ended => _Message(
              icon: Icons.timer_off_outlined,
              title: l10n.browserEndedTitle,
              body: l10n.browserEndedBody,
            ),
            BrowserSharePhase.failed => _Message(
              icon: Icons.error_outline,
              title: l10n.browserFailedTitle,
              body: l10n.browserFailedBody,
            ),
          },
        ),
        bottomNavigationBar: share == null
            ? null
            : _BottomBar(share: share, onLeave: _leave),
      ),
    );
  }

  /// Whether there is room for who downloads beside how to open the page.
  bool get _wide => desktopColumns(context, ref) > 1;

  Widget _open(BrowserShareState share) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final links = share.links;
    // The same network, if it gave this device another address in the meantime.
    final link =
        links.where((l) => l.address == _picked?.address).firstOrNull ??
        links
            .where((l) => l.interfaceName == _picked?.interfaceName)
            .firstOrNull ??
        links.firstOrNull;
    final firewall = chooseNetworkHints(
      status: _status,
      quietTooLong: false,
      sendCouldNotConnect: false,
    ).where((h) => networkHintSettings(h) != null).firstOrNull;
    final visitors = share.visitors.values.toList();
    final howTo = <Widget>[
      const LocalNetworkCard(),
      if (link == null)
        const NetworkHintCard(hint: NetworkHint.noNetwork)
      else ...[
        if (firewall != null)
          NetworkHintCard(
            hint: firewall,
            text: firewall == NetworkHint.windowsPublic
                ? l10n.browserNetworkPublic
                : l10n.browserFirewallBlocks,
          ),
        if (links.length > 1) ...[
          DropdownButton<BrowserShareLink>(
            value: link,
            // Long names of networks go on a second line.
            isExpanded: true,
            itemHeight: null,
            items: [
              for (final l in links)
                DropdownMenuItem(
                  value: l,
                  child: Text('${l.interfaceName} · ${_host(l)}'),
                ),
            ],
            onChanged: (l) => setState(() => _picked = l),
          ),
          const SizedBox(height: 16),
        ],
        _HowToOpen(link: link, code: share.code),
        const SizedBox(height: 16),
        const _BrowserWarning(),
      ],
    ];
    final who = <Widget>[
      Text(l10n.browserVisitors, style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
      if (visitors.isEmpty)
        Text(l10n.browserNobodyYet, style: theme.textTheme.bodyMedium)
      else
        for (final v in visitors.reversed)
          _VisitorCard(visitor: v, files: share.files),
      const SizedBox(height: 24),
      Text(l10n.browserFiles, style: theme.textTheme.titleMedium),
      const SizedBox(height: 4),
      Text(
        visibleName(share.summary.text(l10n)),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium,
      ),
      Text(
        '${l10n.fileCount(share.files.length)} · '
        '${formatBytes(l10n, share.totalSize)}',
        style: theme.textTheme.bodySmall,
      ),
    ];
    if (_wide) {
      Widget card(List<Widget> children) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      );
      return WideColumns(
        columns: [
          [card(howTo)],
          [card(who)],
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [...howTo, const SizedBox(height: 24), ...who],
    );
  }

  static String _host(BrowserShareLink link) => Uri.parse(link.address).host;
}

/// The code to scan, or else to type. Side by side where there is room.
class _HowToOpen extends StatelessWidget {
  const _HowToOpen({required this.link, required this.code});

  final BrowserShareLink link;
  final String code;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final qr = Center(
      child: Container(
        color: Colors.white,
        padding: const EdgeInsets.all(12),
        child: QrImageView(
          key: const Key('browser-qr'),
          data: link.link,
          size: 216,
          padding: EdgeInsets.zero,
          backgroundColor: Colors.white,
          semanticsLabel: l10n.browserQrLabel,
        ),
      ),
    );
    final typed = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.browserType, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 12),
        Text(l10n.browserAddress, style: theme.textTheme.labelMedium),
        SelectableText(
          link.address,
          key: const Key('browser-address'),
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 12),
        Text(l10n.browserCode, style: theme.textTheme.labelMedium),
        SelectableText(
          code,
          key: const Key('browser-code'),
          style: codeStyle(theme.textTheme.titleLarge),
        ),
        const SizedBox(height: 12),
        Text(l10n.browserCodeOpens, style: theme.textTheme.bodySmall),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.browserScan, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, box) =>
              box.maxWidth >= 560 &&
                  MediaQuery.textScalerOf(context).scale(1) <= 1.3
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    qr,
                    const SizedBox(width: 24),
                    Expanded(child: typed),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [qr, const SizedBox(height: 16), typed],
                ),
        ),
      ],
    );
  }
}

/// Says what the browser is about to say, and what it means. Someone who is used to clicking such
/// warnings away without a reason is easy to trick, so this gives the reason.
class _BrowserWarning extends StatelessWidget {
  const _BrowserWarning();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, color: theme.colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.browserWarningTitle,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(l10n.browserWarningBody),
                  const SizedBox(height: 8),
                  Text(l10n.browserWarningSteps),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One browser and what it downloads.
class _VisitorCard extends StatelessWidget {
  const _VisitorCard({required this.visitor, required this.files});

  final BrowserVisitor visitor;
  final List<TransferFile> files;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final v = visitor;
    final small = theme.textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card.outlined(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(deviceIcon(v.kind)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(v.name(l10n), style: theme.textTheme.titleSmall),
                    Text(v.ip, style: small),
                    Text(
                      v.quantumSafe
                          ? l10n.browserQuantumSafe
                          : l10n.browserNotQuantumSafe,
                      style: small,
                    ),
                    for (final MapEntry(key: file, value: d)
                        in v.running.entries) ...[
                      const SizedBox(height: 12),
                      Text(
                        file == null
                            ? l10n.browserAllFiles
                            : file < files.length
                            ? shortFileName(files[file].name)
                            : '',
                      ),
                      const SizedBox(height: 4),
                      SmoothProgress(value: d.size == 0 ? 1 : d.sent / d.size),
                      const SizedBox(height: 4),
                      Text(
                        l10n.sizeProgress(
                          formatBytes(l10n, d.sent),
                          formatBytes(l10n, d.size),
                        ),
                        style: small,
                      ),
                    ],
                    if (v.stopped.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        l10n.browserStoppedEarly,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ],
                    if (v.finished.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Icon(
                            Icons.check_circle,
                            size: 18,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              v.finished.contains(null)
                                  ? l10n.browserAllDone
                                  : l10n.browserFilesDone(v.finished.length),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What is always in sight: whether someone is downloading, and how to stop.
class _BottomBar extends ConsumerWidget {
  const _BottomBar({required this.share, required this.onLeave});

  final BrowserShareState share;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final running = share.running.toList();
    final size = running.fold(0, (sum, d) => sum + d.size);
    final sent = running.fold(0, (sum, d) => sum + d.sent);
    final notifier = ref.read(browserShareProvider.notifier);
    return SafeArea(
      // As wide as the page above it, and no higher than it needs to be.
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: desktopColumns(context, ref) > 1 ? double.infinity : 640,
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (share.isOpen) ...[
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      running.isEmpty
                          ? l10n.browserKeepOpen
                          : l10n.browserDownloading(running.length),
                      key: const Key('browser-status'),
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  if (running.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SmoothProgress(value: size == 0 ? 1 : sent / size),
                  ],
                  const SizedBox(height: 12),
                ],
                // Puts the buttons below each other when they do not fit side by side.
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 8,
                  overflowSpacing: 8,
                  children: switch (share.phase) {
                    BrowserSharePhase.starting => [
                      OutlinedButton(
                        onPressed: onLeave,
                        child: Text(l10n.cancel),
                      ),
                    ],
                    BrowserSharePhase.open => [
                      FilledButton.icon(
                        icon: const Icon(Icons.stop_circle_outlined),
                        label: Text(l10n.stopSharing),
                        onPressed: onLeave,
                      ),
                    ],
                    BrowserSharePhase.ended => [
                      TextButton(onPressed: onLeave, child: Text(l10n.close)),
                      FilledButton(
                        onPressed: notifier.again,
                        child: Text(l10n.browserShareAgain),
                      ),
                    ],
                    BrowserSharePhase.failed => [
                      TextButton(onPressed: onLeave, child: Text(l10n.close)),
                      FilledButton(
                        onPressed: notifier.again,
                        child: Text(l10n.tryAgain),
                      ),
                    ],
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Starting extends StatelessWidget {
  const _Starting();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.l10n.browserStarting),
        const SizedBox(height: 16),
        const LinearProgressIndicator(),
      ],
    ),
  );
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.title, required this.body});

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Icon(icon, size: 40, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            body,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}
