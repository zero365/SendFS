import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:logging/logging.dart';

File? _logFile;
File? _webLogFile;

const _webLoggerNames = {'FileServer', 'DufsProcess', 'Server'};

void initLogger(Level level) {
  Logger.root.level = level;
  Logger.root.onRecord.listen((record) {
    final line = '${record.time} ${'[${record.level.name}]'.padLeft(9)} [${record.loggerName}] ${record.message}';
    // ignore: avoid_print
    print(line);
    _writeToFile(line);

    if (_webLoggerNames.contains(record.loggerName)) {
      _writeToWebFile(line);
    }

    if (record.error != null) {
      // ignore: avoid_print
      print(record.error);
      _writeToFile('${record.error}');
      if (_webLoggerNames.contains(record.loggerName)) {
        _writeToWebFile('${record.error}');
      }
    }

    if (record.stackTrace != null) {
      // ignore: avoid_print
      print(record.stackTrace);
      _writeToFile('${record.stackTrace}');
      if (_webLoggerNames.contains(record.loggerName)) {
        _writeToWebFile('${record.stackTrace}');
      }
    }
  });
}

void _writeToFile(String text) {
  try {
    _logFile ??= _openLogFile('logs.txt');
    _logFile?.writeAsStringSync('$text\n', mode: FileMode.append);
  } catch (_) {
    // ignore
  }
}

void _writeToWebFile(String text) {
  try {
    _webLogFile ??= _openLogFile('web_logs.txt');
    _webLogFile?.writeAsStringSync('$text\n', mode: FileMode.append);
  } catch (_) {
    // ignore
  }
}

File _openLogFile(String name) {
  final executablePath = Platform.resolvedExecutable;
  final executableDir = File(executablePath).parent.path;
  final logPath = path.join(executableDir, name);
  return File(logPath);
}
