import 'dart:io';

import 'package:common/constants.dart';
import 'package:common/model/device.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/settings/network_interfaces_page.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/alias_generator.dart';
import 'package:localsend_app/util/device_type_ext.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/custom_dropdown_button.dart';
import 'package:localsend_app/widget/dialogs/encryption_disabled_notice.dart';
import 'package:localsend_app/widget/dialogs/text_field_tv.dart';
import 'package:localsend_app/widget/dialogs/text_field_with_actions.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';

class WebTab extends StatefulWidget {
  const WebTab();

  @override
  State<WebTab> createState() => _WebTabState();
}

class _WebTabState extends State<WebTab> with Refena {
  late final TextEditingController _aliasController;
  late final TextEditingController _portController;
  late final TextEditingController _timeoutController;
  late final TextEditingController _multicastController;
  late final TextEditingController _deviceModelController;

  @override
  void initState() {
    super.initState();
    _aliasController = TextEditingController();
    _portController = TextEditingController();
    _timeoutController = TextEditingController();
    _multicastController = TextEditingController();
    _deviceModelController = TextEditingController();
    ensureRef((ref) {
      final settings = ref.read(settingsProvider);
      _aliasController.text = settings.alias;
      _portController.text = settings.port.toString();
      _timeoutController.text = settings.discoveryTimeout.toString();
      _multicastController.text = settings.multicastGroup;
      _deviceModelController.text = ref.read(deviceInfoProvider).deviceModel ?? '';
    });
  }

  @override
  void dispose() {
    _aliasController.dispose();
    _portController.dispose();
    _timeoutController.dispose();
    _multicastController.dispose();
    _deviceModelController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch(settingsProvider);
    final serverState = context.watch(serverProvider);
    final deviceInfo = context.watch(deviceInfoProvider);

    return ResponsiveListView(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 40),
      children: [
        SizedBox(height: 30 + MediaQuery.of(context).padding.top),
        Text(t.webTab.title, style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 20),
        SettingsSection(
          title: t.settingsTab.network.title,
          children: [
            AnimatedCrossFade(
              crossFadeState:
                  serverState != null &&
                      (serverState.alias != settings.alias ||
                          serverState.port != settings.port ||
                          serverState.https != settings.https)
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topLeft,
              firstChild: Container(),
              secondChild: Padding(
                padding: const EdgeInsets.only(bottom: 15),
                child: Text(t.settingsTab.network.needRestart, style: TextStyle(color: Theme.of(context).colorScheme.warning)),
              ),
            ),
            SettingsEntry(
              label: '${t.settingsTab.network.server}${serverState == null ? ' (${t.general.offline})' : ''}',
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).inputDecorationTheme.fillColor,
                  borderRadius: Theme.of(context).inputDecorationTheme.borderRadius,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    if (serverState == null)
                      Tooltip(
                        message: t.general.start,
                        child: TextButton(
                          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface),
                          onPressed: () async {
                            try {
                              await ref.notifier(serverProvider).startServerFromSettings();
                            } catch (e) {
                              if (context.mounted) {
                                context.showSnackBar(e.toString());
                              }
                            }
                          },
                          child: const Icon(Icons.play_arrow),
                        ),
                      )
                    else
                      Tooltip(
                        message: t.general.restart,
                        child: TextButton(
                          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface),
                          onPressed: () async {
                            try {
                              final newServerState = await ref.notifier(serverProvider).restartServer(
                                alias: settings.alias,
                                port: settings.port,
                                https: settings.https,
                              );
                              if (newServerState != null) {
                                _aliasController.text = newServerState.alias;
                                _portController.text = newServerState.port.toString();
                                await ref.notifier(settingsProvider).setAlias(newServerState.alias);
                                await ref.notifier(settingsProvider).setPort(newServerState.port);
                              }
                            } catch (e) {
                              if (context.mounted) {
                                context.showSnackBar(e.toString());
                              }
                            }
                          },
                          child: const Icon(Icons.refresh),
                        ),
                      ),
                    Tooltip(
                      message: t.general.stop,
                      child: TextButton(
                        style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface),
                        onPressed: serverState == null ? null : () async {
                          await ref.notifier(serverProvider).stopServer();
                        },
                        child: const Icon(Icons.stop),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SettingsEntry(
              label: t.settingsTab.network.alias,
              child: TextFieldWithActions(
                name: t.settingsTab.network.alias,
                controller: _aliasController,
                onChanged: (s) async {
                  await ref.notifier(settingsProvider).setAlias(s);
                },
                actions: [
                  Tooltip(
                    message: t.settingsTab.network.generateRandomAlias,
                    child: IconButton(
                      onPressed: () async {
                        final newAlias = generateRandomAlias();
                        _aliasController.text = newAlias;
                        await ref.notifier(settingsProvider).setAlias(newAlias);
                      },
                      icon: const Icon(Icons.casino),
                    ),
                  ),
                  Tooltip(
                    message: t.settingsTab.network.useSystemName,
                    child: IconButton(
                      onPressed: () async {
                        final String newAlias;
                        if (Platform.isMacOS) {
                          final result = await Process.run('scutil', ['--get', 'ComputerName']);
                          newAlias = result.stdout.toString().trim();
                        } else {
                          newAlias = Platform.localHostname;
                        }
                        _aliasController.text = newAlias;
                        await ref.notifier(settingsProvider).setAlias(newAlias);
                      },
                      icon: const Icon(Icons.desktop_windows_rounded),
                    ),
                  ),
                ],
              ),
            ),
            if (settings.advancedSettings)
              SettingsEntry(
                label: t.settingsTab.network.deviceType,
                child: CustomDropdownButton<DeviceType>(
                  value: deviceInfo.deviceType,
                  items: DeviceType.values.map((type) {
                    return DropdownMenuItem(
                      value: type,
                      alignment: Alignment.center,
                      child: Icon(type.icon),
                    );
                  }).toList(),
                  onChanged: (type) async {
                    await ref.notifier(settingsProvider).setDeviceType(type);
                  },
                ),
              ),
            if (settings.advancedSettings)
              SettingsEntry(
                label: t.settingsTab.network.deviceModel,
                child: TextFieldTv(
                  name: t.settingsTab.network.deviceModel,
                  controller: _deviceModelController,
                  onChanged: (s) async {
                    await ref.notifier(settingsProvider).setDeviceModel(s);
                  },
                ),
              ),
            if (settings.advancedSettings)
              SettingsEntry(
                label: t.settingsTab.network.port,
                child: TextFieldTv(
                  name: t.settingsTab.network.port,
                  controller: _portController,
                  onChanged: (s) async {
                    final port = int.tryParse(s);
                    if (port != null) {
                      await ref.notifier(settingsProvider).setPort(port);
                    }
                  },
                ),
              ),
            if (settings.advancedSettings)
              ButtonEntry(
                label: t.settingsTab.network.network,
                buttonLabel: switch (settings.networkWhitelist != null || settings.networkBlacklist != null) {
                  true => t.settingsTab.network.networkOptions.filtered,
                  false => t.settingsTab.network.networkOptions.all,
                },
                onTap: () async {
                  await context.push(() => const NetworkInterfacesPage());
                },
              ),
            if (settings.advancedSettings)
              SettingsEntry(
                label: t.settingsTab.network.discoveryTimeout,
                child: TextFieldTv(
                  name: t.settingsTab.network.discoveryTimeout,
                  controller: _timeoutController,
                  onChanged: (s) async {
                    final timeout = int.tryParse(s);
                    if (timeout != null) {
                      await ref.notifier(settingsProvider).setDiscoveryTimeout(timeout);
                    }
                  },
                ),
              ),
            if (settings.advancedSettings)
              BooleanEntry(
                label: t.settingsTab.network.encryption,
                value: settings.https,
                onChanged: (b) async {
                  final old = settings.https;
                  await ref.notifier(settingsProvider).setHttps(b);
                  if (old && !b && context.mounted) {
                    await EncryptionDisabledNotice.open(context);
                  }
                },
              ),
            if (settings.advancedSettings)
              SettingsEntry(
                label: t.settingsTab.network.multicastGroup,
                child: TextFieldTv(
                  name: t.settingsTab.network.multicastGroup,
                  controller: _multicastController,
                  onChanged: (s) async {
                    await ref.notifier(settingsProvider).setMulticastGroup(s);
                  },
                ),
              ),
            AnimatedCrossFade(
              crossFadeState: settings.port != defaultPort ? CrossFadeState.showSecond : CrossFadeState.showFirst,
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topLeft,
              firstChild: Container(),
              secondChild: Padding(
                padding: const EdgeInsets.only(bottom: 15),
                child: Text(
                  t.settingsTab.network.portWarning(defaultPort: defaultPort),
                  style: const TextStyle(color: Colors.grey),
                ),
              ),
            ),
            AnimatedCrossFade(
              crossFadeState: settings.multicastGroup != defaultMulticastGroup ? CrossFadeState.showSecond : CrossFadeState.showFirst,
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topLeft,
              firstChild: Container(),
              secondChild: Padding(
                padding: const EdgeInsets.only(bottom: 15),
                child: Text(
                  t.settingsTab.network.multicastGroupWarning(defaultMulticast: defaultMulticastGroup),
                  style: const TextStyle(color: Colors.grey),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
