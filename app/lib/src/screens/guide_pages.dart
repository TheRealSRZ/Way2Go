import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../android/local_network.dart';
import '../brand.dart';
import '../format.dart';
import '../l10n.dart';
import '../network_help.dart';
import '../rust/api/network.dart' show WindowsFirewall;

/// Whether the guide is for a phone or tablet rather than a PC. Tests override it.
final guideOnAndroidProvider = Provider<bool>((ref) => Platform.isAndroid);

/// The pages of the guide, in order.
enum GuidePage { welcome, connect, code, permissions, send }

/// One page of the guide: a picture, a heading and a few points.
///
/// Button and menu names are the ones the app shows; keep them in step.
class GuidePageView extends ConsumerWidget {
  const GuidePageView({required this.page, super.key});

  final GuidePage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final android = ref.watch(guideOnAndroidProvider);
    final l10n = context.l10n;
    return switch (page) {
      GuidePage.welcome => _Page(
        picture: const [
          _PictureIcon(Icons.computer),
          Way2GoLogo(size: 48),
          _PictureIcon(Icons.smartphone),
        ],
        title: l10n.guideWelcomeTitle,
        intro: l10n.guideWelcomeIntro,
        points: [
          _Point(Icons.cloud_off_outlined, l10n.guideNoInternet),
          _Point(Icons.lock_outline, l10n.guideEncrypted),
          _Point(Icons.download_outlined, l10n.guideNothingSaved),
        ],
      ),
      GuidePage.connect => _Page(
        picture: const [
          _PictureIcon(Icons.computer),
          _PictureIcon(Icons.wifi, small: true),
          _PictureIcon(Icons.smartphone),
        ],
        title: l10n.guideConnectTitle,
        points: [
          _Point(Icons.wifi, l10n.guideSameWifi),
          _Point(Icons.devices, l10n.guideOpenBoth),
          if (ref.watch(localNetworkProvider).isBlocked)
            _Point(Icons.wifi_find, l10n.guideLocalNetwork),
          _Point(
            Icons.qr_code_2,
            android ? l10n.guideNotFoundAndroid : l10n.guideNotFoundPc,
          ),
          _Point(Icons.wifi_tethering, l10n.guideGuestNetworks),
        ],
      ),
      GuidePage.code => _Page(
        picture: const [
          _PictureCode(Icons.computer),
          _PictureIcon(Icons.check_circle_outline, small: true),
          _PictureCode(Icons.smartphone),
        ],
        title: l10n.guideCodeTitle,
        intro: l10n.guideCodeIntro,
        points: [
          _Point(Icons.check_circle_outline, l10n.guideCodesSame),
          _Point(Icons.cancel_outlined, l10n.guideCodesDiffer),
          _Point(Icons.verified_user_outlined, l10n.guideSkipCode),
        ],
      ),
      GuidePage.permissions when android => _Page(
        picture: const [
          _PictureIcon(Icons.photo_camera_outlined),
          _PictureIcon(Icons.notifications_outlined),
        ],
        title: l10n.guidePermissionsTitle,
        intro: l10n.guidePermissionsIntro,
        points: [
          _Point(Icons.photo_camera_outlined, l10n.guideCamera),
          _Point(Icons.notifications_outlined, l10n.guideNotifications),
          _Point(Icons.settings_outlined, l10n.guideChangeLater),
        ],
      ),
      GuidePage.permissions => _Page(
        picture: const [
          _PictureIcon(Icons.smartphone),
          _PictureIcon(Icons.shield_outlined, small: true),
          _PictureIcon(Icons.computer),
        ],
        title: l10n.guideFirewallTitle,
        points: [
          _Point(Icons.shield_outlined, l10n.guideFirewallAsks),
          _Point(Icons.block, l10n.guideFirewallRefused),
        ],
        below: const _FirewallStatus(),
      ),
      GuidePage.send => _Page(
        picture: [
          const _PictureIcon(Icons.insert_drive_file_outlined),
          const _PictureIcon(Icons.arrow_forward, small: true),
          _PictureIcon(android ? Icons.computer : Icons.smartphone),
        ],
        title: l10n.guideSendTitle,
        points: [
          _Point(
            Icons.touch_app_outlined,
            android ? l10n.guideChooseAndroid : l10n.guideChoosePc,
          ),
          _Point(
            android ? Icons.share_outlined : Icons.upload_file,
            android ? l10n.guideShare : l10n.guideDrag,
          ),
          _Point(Icons.download_outlined, l10n.guideReceive),
          _Point(Icons.help_outline, l10n.guideOpenAgain),
        ],
      ),
    };
  }
}

/// The layout every page shares.
class _Page extends StatelessWidget {
  const _Page({
    required this.picture,
    required this.title,
    required this.points,
    this.intro,
    this.below,
  });

  /// Drawn in a row above the text. Says nothing the text does not, so screen readers skip it.
  final List<Widget> picture;
  final String title;
  final String? intro;
  final List<Widget> points;
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Card.filled(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.primaryContainer,
            child: SizedBox(
              height: 136,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(spacing: 24, children: picture),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Semantics(
          header: true,
          child: Text(title, style: theme.textTheme.headlineSmall),
        ),
        if (intro != null) ...[
          const SizedBox(height: 8),
          Text(intro!, style: theme.textTheme.bodyLarge),
        ],
        const SizedBox(height: 8),
        ...points,
        ?below,
      ],
    );
  }
}

class _Point extends StatelessWidget {
  const _Point(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: theme.colorScheme.primary),
          const SizedBox(width: 16),
          Expanded(child: Text(text, style: theme.textTheme.bodyLarge)),
        ],
      ),
    );
  }
}

class _PictureIcon extends StatelessWidget {
  const _PictureIcon(this.icon, {this.small = false});

  final IconData icon;
  final bool small;

  @override
  Widget build(BuildContext context) => Icon(
    icon,
    size: small ? 40 : 72,
    color: Theme.of(context).colorScheme.onPrimaryContainer,
  );
}

/// A device showing a verification code. The code is made up.
class _PictureCode extends StatelessWidget {
  const _PictureCode(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onPrimaryContainer;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 48, color: color),
        const SizedBox(height: 8),
        Text(
          groupCode('QWER5678TYUI'),
          // Part of the picture, which is scaled to fit as a whole.
          textScaler: TextScaler.noScaling,
          style: codeStyle(Theme.of(context).textTheme.titleMedium)
              ?.copyWith(color: color),
        ),
      ],
    );
  }
}

/// What Windows Firewall does right now: the same hint as on the home screen when it is in the
/// way, otherwise what to know about new networks.
class _FirewallStatus extends ConsumerStatefulWidget {
  const _FirewallStatus();

  @override
  ConsumerState<_FirewallStatus> createState() => _FirewallStatusState();
}

class _FirewallStatusState extends ConsumerState<_FirewallStatus> {
  NetworkStatus? _status;
  late final Timer _recheck;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
    _recheck = Timer.periodic(networkRecheckInterval, (_) => _read());
    // Coming back from the firewall's question or from Windows Settings: look again.
    _lifecycle = AppLifecycleListener(onResume: _read);
  }

  @override
  void dispose() {
    _recheck.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    NetworkStatus? status;
    try {
      status = await ref.read(networkStatusReaderProvider)();
    } on Object {
      // Not knowing is fine: the page then shows the general advice.
      status = null;
    }
    if (mounted && status != _status) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) {
    final blocked = chooseNetworkHints(
      status: _status,
      quietTooLong: false,
      sendCouldNotConnect: false,
    ).where((hint) => networkHintSettings(hint) != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (blocked.isEmpty)
          _Point(Icons.wifi_tethering, context.l10n.guideNewNetworksPublic)
        else
          for (final hint in blocked)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: NetworkHintCard(hint: hint),
            ),
        if (_status?.windowsFirewall == WindowsFirewall.allows)
          _Point(Icons.check_circle_outline, context.l10n.guideFirewallAllows),
      ],
    );
  }
}
