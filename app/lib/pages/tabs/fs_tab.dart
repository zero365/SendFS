import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/dialogs/text_field_tv.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

class FsTab extends StatefulWidget {
  const FsTab();

  @override
  State<FsTab> createState() => _FsTabState();
}

class _FsTabState extends State<FsTab> with Refena {
  late final TextEditingController _dufsAuthUserController;
  late final TextEditingController _dufsAuthPassController;

  @override
  void initState() {
    super.initState();
    _dufsAuthUserController = TextEditingController();
    _dufsAuthPassController = TextEditingController();
    ensureRef((ref) {
      final settings = ref.read(settingsProvider);
      _dufsAuthUserController.text = settings.dufsAuthUser ?? '';
      _dufsAuthPassController.text = settings.dufsAuthPass ?? '';
    });
  }

  @override
  void dispose() {
    _dufsAuthUserController.dispose();
    _dufsAuthPassController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch(settingsProvider);
    final serverState = context.watch(serverProvider);
    final networkState = context.watch(localIpProvider);
    final theme = Theme.of(context);
    final isRunning = settings.dufsEnabled;
    final ip = networkState.localIps.isNotEmpty ? networkState.localIps.first : null;
    final scheme = (serverState?.https ?? settings.https) ? 'https' : 'http';
    final port = serverState?.port ?? settings.port;
    final url = ip != null ? '$scheme://$ip:$port/fs/' : null;

    return ResponsiveListView(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 40),
      children: [
        SizedBox(height: 30 + MediaQuery.of(context).padding.top),
        Text(t.settingsTab.dufs.title, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 20),

        // Server status + address — pinned at the top
        SettingsSection(
          title: t.settingsTab.dufs.status,
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isRunning ? Colors.green : theme.colorScheme.outline,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  isRunning ? t.settingsTab.dufs.running : t.settingsTab.dufs.stopped,
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: 15),
            if (url == null)
              Text(
                t.settingsTab.dufs.noLocalIp,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else ...[
              Text(
                t.settingsTab.dufs.serverAddress,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              SelectableText(
                url,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.open_in_browser),
                      label: Text(t.settingsTab.dufs.openInBrowser),
                      onPressed: isRunning
                          ? () async {
                              await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                            }
                          : null,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.content_copy),
                      label: Text(t.general.copy),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: url));
                        if (context.mounted) {
                          context.showSnackBar(t.general.copiedToClipboard);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
            ],
          ],
        ),

        SettingsSection(
          title: t.settingsTab.dufs.title,
          children: [
            Text(t.settingsTab.dufs.description, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 15),
            BooleanEntry(
              label: t.settingsTab.dufs.enabled,
              value: settings.dufsEnabled,
              onChanged: (b) async {
                await ref.notifier(settingsProvider).setDufsEnabled(b);
              },
            ),
            if (settings.dufsEnabled) ...[
              BooleanEntry(
                label: t.settingsTab.dufs.allowUpload,
                value: settings.dufsAllowUpload,
                onChanged: (b) async {
                  await ref.notifier(settingsProvider).setDufsAllowUpload(b);
                },
              ),
              BooleanEntry(
                label: t.settingsTab.dufs.allowDelete,
                value: settings.dufsAllowDelete,
                onChanged: (b) async {
                  await ref.notifier(settingsProvider).setDufsAllowDelete(b);
                },
              ),
              BooleanEntry(
                label: t.settingsTab.dufs.allowSearch,
                value: settings.dufsAllowSearch,
                onChanged: (b) async {
                  await ref.notifier(settingsProvider).setDufsAllowSearch(b);
                },
              ),
              BooleanEntry(
                label: t.settingsTab.dufs.allowArchive,
                value: settings.dufsAllowArchive,
                onChanged: (b) async {
                  await ref.notifier(settingsProvider).setDufsAllowArchive(b);
                },
              ),
              BooleanEntry(
                label: t.settingsTab.dufs.enableCors,
                value: settings.dufsEnableCors,
                onChanged: (b) async {
                  await ref.notifier(settingsProvider).setDufsEnableCors(b);
                },
              ),
              SettingsEntry(
                label: t.settingsTab.dufs.authUser,
                child: TextFieldTv(
                  name: t.settingsTab.dufs.authUser,
                  controller: _dufsAuthUserController,
                  onChanged: (s) async {
                    await ref.notifier(settingsProvider).setDufsAuthUser(s.isEmpty ? null : s);
                  },
                ),
              ),
              SettingsEntry(
                label: t.settingsTab.dufs.authPass,
                child: TextFieldTv(
                  name: t.settingsTab.dufs.authPass,
                  controller: _dufsAuthPassController,
                  onChanged: (s) async {
                    await ref.notifier(settingsProvider).setDufsAuthPass(s.isEmpty ? null : s);
                  },
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
