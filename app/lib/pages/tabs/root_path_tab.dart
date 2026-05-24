import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:localsend_app/util/native/pick_directory_path.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:refena_flutter/refena_flutter.dart';

class RootPathTab extends StatefulWidget {
  const RootPathTab();

  @override
  State<RootPathTab> createState() => _RootPathTabState();
}

class _RootPathTabState extends State<RootPathTab> with Refena {
  String? _defaultPath;

  @override
  void initState() {
    super.initState();
    _loadDefault();
  }

  Future<void> _loadDefault() async {
    final path = await getDefaultDestinationDirectory();
    if (mounted) {
      setState(() => _defaultPath = path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch(settingsProvider);
    final theme = Theme.of(context);
    final isDefault = settings.dufsRootPath == null || settings.dufsRootPath!.isEmpty;
    final effectivePath = isDefault ? (_defaultPath ?? '...') : settings.dufsRootPath!;

    return ResponsiveListView(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 40),
      children: [
        SizedBox(height: 30 + MediaQuery.of(context).padding.top),
        Text(t.settingsTab.dufs.rootPath, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(
          t.settingsTab.dufs.rootPathDescription,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        SettingsSection(
          title: t.settingsTab.dufs.rootPathCurrent,
          children: [
            _PathDisplay(
              path: effectivePath,
              isDefault: isDefault,
            ),
            const SizedBox(height: 15),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.folder_open),
                    label: Text(t.settingsTab.dufs.rootPathChoose),
                    onPressed: () async {
                      final path = await pickDirectoryPath();
                      if (path != null) {
                        await ref.notifier(settingsProvider).setDufsRootPath(path);
                      }
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.restart_alt),
                    label: Text(t.settingsTab.dufs.rootPathReset),
                    onPressed: isDefault
                        ? null
                        : () async {
                            await ref.notifier(settingsProvider).setDufsRootPath(null);
                          },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
          ],
        ),
      ],
    );
  }
}

class _PathDisplay extends StatelessWidget {
  final String path;
  final bool isDefault;

  const _PathDisplay({required this.path, required this.isDefault});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: theme.inputDecorationTheme.fillColor,
        borderRadius: theme.inputDecorationTheme.borderRadius,
      ),
      child: Row(
        children: [
          Icon(
            isDefault ? Icons.download : Icons.folder,
            size: 22,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isDefault)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      t.settingsTab.dufs.rootPathDefault,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                SelectableText(
                  path,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
