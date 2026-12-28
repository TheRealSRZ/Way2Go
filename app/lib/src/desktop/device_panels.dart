import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../format.dart';
import '../l10n.dart';
import '../network_help.dart';
import '../rust/api/network.dart' show WindowsFirewall;
import '../state/providers.dart';
import '../state/settings.dart';
import '../state/trusted.dart';
import '../state/updates.dart';
import 'wide.dart';

/// Where devices find each other: `MULTICAST_GROUP` in the core.
const multicastGroup = '224.0.0.168';

/// Who this device is to others, and what they may do.
class ThisDevicePanel extends ConsumerWidget {
  const ThisDevicePanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fingerprint = groupFingerprint(
      ref.watch(thisDeviceProvider).fingerprint,
    );
    final settings = ref.watch(settingsProvider);
    final automatic = ref.watch(
      trustedProvider.select(
        (devices) => devices.values.where((d) => d.autoAccept).length,
      ),
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = context.l10n;
    return Panel(
      title: l10n.thisDevice,
      children: [
        Row(
          spacing: 12,
          children: [
            const Icon(Icons.computer, size: 32),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    settings.deviceName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                  Row(
                    spacing: 6,
                    children: [
                      Icon(
                        settings.receiving
                            ? Icons.check_circle
                            : Icons.do_not_disturb_on_outlined,
                        size: withText(context, 16),
                        color: settings.receiving
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                      Expanded(
                        child: Text(
                          settings.receiving
                              ? l10n.receivingOnTitle
                              : l10n.receivingOffTitle,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        _Long(
          label: l10n.fingerprint,
          value: fingerprint,
          style: codeStyle(theme.textTheme.bodySmall),
        ),
        if (settings.saveDir.isNotEmpty)
          _Long(
            label: l10n.receivedFilesGoTo,
            value: settings.saveDir,
            style: theme.textTheme.bodySmall,
          ),
        Fact(
          label: l10n.whoCanSend,
          value: _senders(l10n, settings),
          detail: !settings.receiving
              ? null
              : automatic == 0
              ? l10n.youDecide
              : l10n.youDecideMostly(automatic),
        ),
      ],
    );
  }

  static String _senders(AppLocalizations l10n, AppSettings settings) =>
      switch ((settings.onlyTrusted, settings.pin.isNotEmpty)) {
        _ when !settings.receiving => l10n.sendersNobody,
        (false, true) when settings.hidden => l10n.sendersHiddenWithPin,
        (false, false) when settings.hidden => l10n.sendersHidden,
        (true, true) => l10n.sendersTrustedWithPin,
        (true, false) => l10n.sendersTrusted,
        (false, true) => l10n.sendersWithPin,
        (false, false) => l10n.sendersAnyone,
      };
}

/// A value too long to stand beside its label, with a button to copy it.
class _Long extends StatelessWidget {
  const _Long({required this.label, required this.value, required this.style});

  final String label;
  final String value;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Row(
          children: [
            Expanded(child: SelectableText(value, style: style)),
            CopyIconButton(text: value),
          ],
        ),
      ],
    );
  }
}

/// The networks this device is on, and what others need to reach it.
class NetworkPanel extends ConsumerWidget {
  const NetworkPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final status = ref.watch(networkStatusProvider);
    final firewall = status?.windowsFirewall;
    return Panel(
      title: l10n.network,
      children: [
        if (status != null && status.interfaces.isEmpty)
          Fact(
            label: l10n.ipAddress,
            value: l10n.noNetworkFound,
            icon: Icons.wifi_off,
            problem: true,
          ),
        for (final i in status?.interfaces ?? const [])
          Fact(
            label: i.name,
            value: '${i.ip}/${i.prefixLen}',
            detail: i.virtualAdapter ? l10n.virtualAdapter : null,
            copy: i.ip,
          ),
        Fact(
          label: l10n.port,
          value: l10n.portUse('${ref.watch(backendProvider).port}'),
        ),
        Fact(label: l10n.multicastGroup, value: multicastGroup),
        if (firewall != null)
          Fact(
            label: l10n.windowsFirewall,
            value: firewall == WindowsFirewall.allows
                ? l10n.firewallAllows
                : l10n.firewallBlocks,
            icon: firewall == WindowsFirewall.allows
                ? Icons.check_circle
                : Icons.error_outline,
            problem: firewall != WindowsFirewall.allows,
          ),
      ],
    );
  }
}

/// How transfers are protected, and what leaves this device.
class PrivacyPanel extends ConsumerWidget {
  const PrivacyPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final summary = ref.watch(cryptoSummaryProvider);
    final asksGitHub =
        ref.watch(updateCheckAvailableProvider) &&
        ref.watch(settingsProvider.select((s) => s.checkUpdates));
    return Panel(
      title: l10n.privacy,
      children: [
        if (summary.isNotEmpty) Fact(label: l10n.encryption, value: summary),
        Fact(
          label: l10n.othersSee,
          value: ref.watch(settingsProvider.select((s) => s.hidden))
              ? l10n.othersSeeHidden
              : l10n.othersSeeWhat,
        ),
        Fact(
          label: l10n.internetUse,
          value: asksGitHub ? l10n.internetOn : l10n.internetOff,
        ),
      ],
    );
  }
}
