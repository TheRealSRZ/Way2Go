import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../android/local_network.dart';
import '../brand.dart';
import '../desktop/device_panels.dart';
import '../desktop/transfers_pane.dart';
import '../desktop/wide.dart';
import '../format.dart';
import '../l10n.dart';
import '../network_help.dart';
import '../notices.dart';
import '../rust/api/types.dart';
import '../send_flow.dart';
import '../state/device_groups.dart';
import '../state/hiding.dart';
import '../state/incoming.dart';
import '../state/nearby.dart';
import '../state/outgoing.dart';
import '../state/providers.dart';
import '../state/ready_files.dart';
import '../state/settings.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/handoff.dart';
import '../widgets/hiding.dart';
import '../widgets/several_devices.dart';
import '../widgets/text.dart';
import '../widgets/trust.dart';
import '../widgets/updates.dart';
import 'browser_share_screen.dart';
import 'guide_screen.dart';
import 'history_screen.dart';
import 'pairing_screen.dart';
import 'receive_screen.dart';
import 'settings_screen.dart';
import 'transfers_screen.dart';
import 'write_text_screen.dart';

/// First screen: nearby devices to send to, and this device's details. On a wide Windows window also
/// the transfers and the network, side by side.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scanning = ref.watch(nearbyProvider.select((s) => s.scanning));
    final columns = desktopColumns(context, ref);
    final l10n = context.l10n;
    void open(Widget screen) =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => screen));
    final actions = [
      (
        text: l10n.pairWithQrCode,
        icon: Icons.qr_code_2,
        onPressed: () => open(const PairingScreen()),
      ),
      (
        text: l10n.scanNetwork,
        icon: Icons.refresh,
        onPressed: scanning ? null : () => _scan(context, ref),
      ),
      (
        text: l10n.history,
        icon: Icons.history,
        onPressed: () => open(const HistoryScreen()),
      ),
      (
        text: l10n.settings,
        icon: Icons.settings_outlined,
        onPressed: () => open(const SettingsScreen()),
      ),
    ];
    final picking = ref.watch(devicePickProvider) != null;
    final page = Scaffold(
      appBar: AppBar(
        // Shrinks rather than being cut off next to the buttons in large text.
        title: const FittedBox(fit: BoxFit.scaleDown, child: Way2GoTitle()),
        actions: [
          for (final a in actions)
            if (columns > 1)
              // Room for words, so nobody has to guess what a picture means.
              TextButton.icon(
                icon: Icon(a.icon),
                label: Text(a.text),
                style: TextButton.styleFrom(
                  // As quiet as the pictures alone, so that the devices stand out.
                  foregroundColor: Theme.of(context)
                      .colorScheme
                      .onSurfaceVariant,
                ),
                onPressed: a.onPressed,
              )
            else
              IconButton(
                tooltip: a.text,
                icon: Icon(a.icon),
                onPressed: a.onPressed,
              ),
          if (columns > 1) const SizedBox(width: 8),
        ],
        bottom: scanning
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: columns > 1
          ? _WideHome(columns: columns)
          : RefreshIndicator(
              onRefresh: () => _scan(context, ref),
              child: Readable(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: const [
                    _StartupNoticeBanner(),
                    _ReceivingOffBanner(),
                    _HiddenBanner(),
                    _ActiveTransfers(),
                    LocalNetworkCard(),
                    ReceivedTextsCard(),
                    NetworkHints(),
                    ReadyFilesCard(),
                    UpdateCard(),
                    _SendToHeading(),
                    SizedBox(height: 8),
                    _Devices(),
                    _Incompatible(),
                    SizedBox(height: 8),
                    BrowserShareTile(),
                    SizedBox(height: 24),
                    _ThisDeviceCard(),
                  ],
                ),
              ),
            ),
      // Below the page, where it stays in sight however many devices there are.
      bottomNavigationBar: picking && columns == 1 ? const PickBar() : null,
    );
    return PopScope(
      canPop: !picking,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(devicePickProvider.notifier).stop();
      },
      child: page,
    );
  }
}

/// The home screen on a wide window: who to send to, what is going on, and this device. With two
/// columns the last two share one.
class _WideHome extends StatelessWidget {
  const _WideHome({required this.columns});

  final int columns;

  @override
  Widget build(BuildContext context) {
    const about = [ThisDevicePanel(), NetworkPanel(), PrivacyPanel()];
    return FlushCards(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Expanded(flex: 11, child: _SendColumn()),
          if (columns > 2)
            const Expanded(
              flex: 11,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: wideGap),
                child: TransfersPane(fills: true),
              ),
            ),
          Expanded(
            flex: 10,
            child: SingleChildScrollView(
              // The column before this one has its own space around it, the transfers have not.
              padding: EdgeInsets.fromLTRB(
                columns > 2 ? wideGap : 0,
                wideGap,
                wideGap,
                wideGap,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: wideGap,
                children: [
                  if (columns == 2) const TransfersPane(fills: false),
                  ...about,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Tips and warnings, and below them the devices, as high as the window. Scrolls if there is not
/// enough room.
class _SendColumn extends StatelessWidget {
  const _SendColumn();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(wideGap),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: wideGap,
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverList.list(
                children: const [
                  _StartupNoticeBanner(),
                  _ReceivingOffBanner(),
                  _HiddenBanner(),
                  ReceivedTextsCard(),
                  NetworkHints(),
                  ReadyFilesCard(),
                  UpdateCard(),
                ],
              ),
              const SliverFillAtLeast(child: _WideDevices()),
            ],
          ),
        ),
        const BrowserShareTile(),
      ],
    ),
  );
}

/// The devices in a card of their own height or more, with the drop hint at its lower edge.
class _WideDevices extends ConsumerWidget {
  const _WideDevices();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nearby = ref.watch(nearbyProvider);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        // Shares out the height that is left over.
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 8, 4),
                child: _SendToHeading(inCard: true),
              ),
              for (final d in nearby.devices) _DeviceTile(device: d),
              const SeveralDevicesTiles(),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: _Incompatible(),
              ),
            ],
          ),
          if (nearby.devices.isEmpty) _NoDevices(scanning: nearby.scanning),
          if (ref.watch(devicePickProvider) != null)
            const PickBar()
          else
            const Column(children: [Divider(height: 1), _DropHint()]),
        ],
      ),
    );
  }
}

/// "Send to", with the ways to do that without the list of devices.
class _SendToHeading extends ConsumerWidget {
  const _SendToHeading({this.inCard = false});

  /// Whether it is the heading of a card, like those beside it.
  final bool inCard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    // The buttons go below the heading when they do not fit on one line.
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        if (inCard)
          PanelHeading(l10n.sendTo)
        else
          Text(l10n.sendTo, style: Theme.of(context).textTheme.titleMedium),
        Wrap(
          children: [
            TextButton.icon(
              icon: const Icon(Icons.notes),
              label: Text(l10n.writeText),
              onPressed: () => _writeText(context, ref),
            ),
            TextButton.icon(
              icon: const Icon(Icons.dialpad),
              label: Text(l10n.enterIpAddress),
              onPressed: () => _enterAddress(context, ref),
            ),
          ],
        ),
      ],
    );
  }
}

/// The devices to send to, or what to do when there are none.
class _Devices extends ConsumerWidget {
  const _Devices();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nearby = ref.watch(nearbyProvider);
    final devices = nearby.devices;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: devices.isEmpty
          ? _NoDevices(scanning: nearby.scanning)
          : Column(
              children: [
                for (final device in devices) _DeviceTile(device: device),
                const SeveralDevicesTiles(),
              ],
            ),
    );
  }
}

/// Says that files can be dropped, which nothing else on the screen shows.
class _DropHint extends StatelessWidget {
  const _DropHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        spacing: 12,
        children: [
          Icon(
            Icons.upload_file,
            size: 20,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          Expanded(
            child: Text(
              context.l10n.dropHint,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// Devices that need another version of Way2Go.
class _Incompatible extends ConsumerWidget {
  const _Incompatible();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final incompatible = ref.watch(
      nearbyProvider.select((s) => s.incompatible),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final MapEntry(key: ip, value: name) in incompatible.entries)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              context.l10n.incompatibleDevice(name.isEmpty ? ip : name),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

/// Scans the network, or says why not while this device is hidden.
Future<void> _scan(BuildContext context, WidgetRef ref) async {
  if (ref.read(settingsProvider).hidden) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.l10n.hiddenNoScan)));
    return;
  }
  await ref.read(nearbyProvider.notifier).scan();
}

Future<void> _enterAddress(BuildContext context, WidgetRef ref) async {
  final device = await showDialog<NearbyDevice>(
    context: context,
    builder: (_) => const EnterAddressDialog(),
  );
  if (device != null && context.mounted) {
    await sendTo(context, ref, device);
  }
}

/// Text to send, for whichever device the user chooses next: from the list, by address or by QR code,
/// as with shared files.
Future<void> _writeText(BuildContext context, WidgetRef ref) async {
  final text = await writeText(context);
  if (text != null && context.mounted) {
    ref.read(readyFilesProvider.notifier).writeText(text);
  }
}

/// One device to send to: trusted ones carry a badge, and one using a trusted device's name
/// with another identity carries a warning.
class _DeviceTile extends ConsumerWidget {
  const _DeviceTile({required this.device});

  final NearbyDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trustedList = ref.watch(trustedProvider);
    final trusted = trustedList[device.fingerprint];
    final impersonated = ref
        .read(trustedProvider.notifier)
        .impersonated(device.fingerprint, device.name);
    final pick = ref.watch(devicePickProvider);
    void toggle() =>
        ref.read(devicePickProvider.notifier).toggle(device.fingerprint);
    final theme = Theme.of(context);
    final address = '${device.ip} · ${shortFingerprint(device.fingerprint)}';
    return ListTile(
      leading: Icon(
        impersonated != null ? Icons.gpp_bad_outlined : deviceIcon(device.kind),
        color: impersonated != null ? theme.colorScheme.error : null,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              trusted?.displayName ?? device.name,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (trusted != null) ...[
            const SizedBox(width: 8),
            const TrustedBadge(),
          ],
        ],
      ),
      subtitle: impersonated != null
          ? Text(
              '${context.l10n.identityChanged} · $address',
              style: TextStyle(color: theme.colorScheme.error),
            )
          : Text(address),
      trailing: pick == null
          ? const Icon(Icons.send_outlined)
          : impersonated != null
          ? null
          : Checkbox(
              value: pick.chosen.contains(device.fingerprint),
              onChanged: (_) => toggle(),
            ),
      // One that may pose as another cannot be ticked. Tapping it explains why.
      onTap: pick == null || impersonated != null
          ? () => sendTo(context, ref, device)
          : toggle,
    );
  }
}

/// Shown while receiving is off, so the user knows why nobody can send to them.
class _ReceivingOffBanner extends ConsumerWidget {
  const _ReceivingOffBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    if (settings.receiving) return const SizedBox.shrink();
    final l10n = context.l10n;
    return _Notice(
      key: const Key('receiving-off'),
      icon: Icons.do_not_disturb_on_outlined,
      title: l10n.receivingOffTitle,
      body: l10n.receivingOffBody,
      action: l10n.turnOnReceiving,
      onAction: () async {
        try {
          await ref
              .read(settingsProvider.notifier)
              .apply((settings) => settings.copyWith(receiving: true));
        } on Object {
          if (context.mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(l10n.receivingFailed)));
          }
        }
      },
    );
  }
}

/// Shown while this device is hidden, so the user knows why others do not find it.
class _HiddenBanner extends ConsumerWidget {
  const _HiddenBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    if (!settings.hidden) return const SizedBox.shrink();
    final l10n = context.l10n;
    if (ref.watch(hidingProvider) == HidingStatus.unsure) {
      return _Notice(
        key: const Key('hiding-unsure'),
        icon: Icons.error_outline,
        problem: true,
        title: l10n.hidingUnsureTitle,
        body: l10n.hidingUnsureBody,
        action: l10n.tryAgain,
        onAction: ref.read(hidingProvider.notifier).retry,
      );
    }
    return _Notice(
      key: const Key('hidden'),
      icon: Icons.visibility_off_outlined,
      title: l10n.hiddenTitle,
      body: hiddenExplained(l10n, settings),
      action: l10n.showThisDevice,
      onAction: () => changeHidden(context, ref, on: false),
    );
  }
}

/// Something from startup the user should act on.
class _StartupNoticeBanner extends ConsumerWidget {
  const _StartupNoticeBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(startupNoticeProvider);
    if (notice == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final (icon, title, body) = switch (notice) {
      StartupNotice.pinLost => (
        Icons.pin_outlined,
        l10n.pinLostTitle,
        l10n.pinLostBody,
      ),
      StartupNotice.settingsAndPinLost => (
        Icons.settings_outlined,
        l10n.settingsLostTitle,
        l10n.settingsAndPinLostBody,
      ),
      StartupNotice.settingsLost => (
        Icons.settings_outlined,
        l10n.settingsLostTitle,
        l10n.settingsLostBody,
      ),
    };
    return _Notice(
      icon: icon,
      title: title,
      body: body,
      action: l10n.openSettings,
      onAction: () {
        ref.read(startupNoticeProvider.notifier).dismiss();
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
      },
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    required this.onAction,
    this.problem = false,
    super.key,
  });

  final IconData icon;
  final String title;
  final String body;
  final String action;
  final VoidCallback onAction;

  /// Whether something is wrong, rather than only good to know.
  final bool problem;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card.outlined(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    color: problem
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(title, style: theme.textTheme.titleSmall),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 36),
                child: Text(body, style: theme.textTheme.bodySmall),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: onAction, child: Text(action)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoDevices extends ConsumerWidget {
  const _NoDevices({required this.scanning});

  final bool scanning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.wifi_find, size: 40, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(
            scanning ? l10n.lookingForDevices : l10n.noDevicesTitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            l10n.noDevicesBody,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(l10n.pairWithQrCode),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PairingScreen()),
            ),
          ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => openGuide(context),
            child: Text(l10n.howWay2GoWorks),
          ),
        ],
      ),
    );
  }
}

/// Banners for transfers running behind other screens.
class _ActiveTransfers extends ConsumerWidget {
  const _ActiveTransfers();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final incoming = ref.watch(incomingProvider);
    final queue = ref.watch(sendQueueProvider);
    final running = runningGroup(queue);
    final active = queue.where((t) => t.isActive).toList();
    // A code to compare comes first: the other device waits for only two minutes.
    final outgoing = running.confirming ?? active.firstOrNull;
    final waiting = queue.where((t) => t.isQueued).length;
    final failed = queue.where((t) => t.status == SendStatus.failed).toList();
    final l10n = context.l10n;
    final banners = <Widget>[
      if (incoming != null &&
          (incoming.isPrompt ||
              incoming.status == IncomingStatus.receiving ||
              incoming.isNews))
        _Banner(
          icon: incomingIcon(incoming),
          text: incoming.isNews
              ? incomingHeadline(l10n, incoming)
              : incoming.isPrompt
              ? wantsToSend(l10n, incoming, incoming.senderName)
              : l10n.receivingPercent(
                  incoming.senderName,
                  (incoming.fraction * 100).round(),
                ),
          detail: incoming.isNews && incoming.status == IncomingStatus.finished
              ? l10n.fromDevice(incoming.senderName)
              : null,
          onTap: () =>
              ref.read(receiveRouteProvider).show(Navigator.of(context)),
        ),
      if (outgoing != null)
        _Banner(
          icon: Icons.upload,
          text: outgoing.status == SendStatus.confirming
              ? l10n.compareCodeWith(outgoing.device.name)
              : active.length > 1
              ? switch (running.percent) {
                  null => l10n.sendingToDevices(active.length),
                  final percent => l10n.sendingToDevicesPercent(
                    active.length,
                    percent,
                  ),
                }
              : outgoing.isText
              ? l10n.sendingTextTo(outgoing.device.name)
              : l10n.sendingPercent(
                  outgoing.device.name,
                  (outgoing.fraction * 100).round(),
                ),
          detail: waiting == 0 ? null : l10n.moreWaiting(waiting),
          onTap: () => openTransfers(context, queue),
        ),
      if (failed.isNotEmpty)
        _Banner(
          icon: Icons.error_outline,
          text: failed.length == 1
              ? l10n.sendingFailed(failed.single.device.name)
              : l10n.transfersFailed(failed.length),
          onTap: () => openTransfers(context, queue),
        ),
    ];
    return Column(children: banners);
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.text,
    required this.onTap,
    this.detail,
  });

  final IconData icon;
  final String text;
  final String? detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Card.filled(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Icon(icon),
        title: Text(text),
        subtitle: detail == null ? null : Text(detail!),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    ),
  );
}

class _ThisDeviceCard extends ConsumerWidget {
  const _ThisDeviceCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(thisDeviceProvider);
    final name = ref.watch(settingsProvider.select((s) => s.deviceName));
    final summary = ref.watch(cryptoSummaryProvider);
    final saveDir = ref.watch(saveDirProvider);
    final theme = Theme.of(context);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.l10n.thisDevice, style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            Text(name, style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            Text(context.l10n.fingerprint, style: theme.textTheme.labelMedium),
            SelectableText(
              groupFingerprint(device.fingerprint),
              style: codeStyle(theme.textTheme.bodyMedium),
            ),
            if (saveDir.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                context.l10n.receivedFilesGoTo,
                style: theme.textTheme.labelMedium,
              ),
              SelectableText(saveDir, style: theme.textTheme.bodyMedium),
            ],
            if (summary.isNotEmpty) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    Icons.lock_outline,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(summary, style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Asks for an IP address and looks the device up. Pops with the device found.
class EnterAddressDialog extends ConsumerStatefulWidget {
  const EnterAddressDialog({super.key});

  @override
  ConsumerState<EnterAddressDialog> createState() => _EnterAddressDialogState();
}

class _EnterAddressDialogState extends ConsumerState<EnterAddressDialog> {
  final _controller = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final l10n = context.l10n;
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = l10n.enterAddressEmpty);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final device = await ref.read(nearbyProvider.notifier).lookup(text);
      if (mounted) Navigator.of(context).pop(device);
    } on OwnDeviceException {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = l10n.ownAddressError;
        });
      }
    } on LocalNetworkBlocked {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = l10n.localNetworkBlocked;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = l10n.noDeviceAtAddress(text);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.enterIpAddress),
    content: TextField(
      controller: _controller,
      autofocus: true,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      enabled: !_busy,
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _connect(),
      decoration: InputDecoration(
        labelText: context.l10n.ipAddress,
        hintText: '192.168.1.20',
        helperText: context.l10n.enterAddressHelp,
        helperMaxLines: 3,
        errorText: _error,
        errorMaxLines: 6,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: _busy ? null : _connect,
        child: Text(_busy ? context.l10n.connecting : context.l10n.connect),
      ),
    ],
  );
}
