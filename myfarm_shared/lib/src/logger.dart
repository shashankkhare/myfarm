import 'dart:io';

import 'package:logger/logger.dart';

/// Rolling file + console [LogOutput] modeled on MoonyPanda's logger.
/// Buffers early boot lines until [attachLogDir] is called, and rotates
/// `myfarm.log` to `myfarm.log.old` when it exceeds 10 MB.
class _FarmFileOutput extends LogOutput {
  static const int _maxLogBytes = 10 * 1024 * 1024;
  File? _logFile;
  final List<String> _pendingLines = [];

  void attachDir(String dirPath, {String fileName = 'myfarm.log'}) {
    try {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      _logFile = File('${dir.path}/$fileName');
      if (_pendingLines.isNotEmpty) {
        _writeRaw('${_pendingLines.join('\n')}\n');
        _pendingLines.clear();
      }
    } catch (_) {
      // Fall back to console-only logging if filesystem is unavailable.
    }
  }

  File? get logFile => _logFile;

  @override
  void output(OutputEvent event) {
    final ts = DateTime.now().toIso8601String();
    final plainLines = event.lines
        .map((l) => '[$ts] ${l.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), '')}')
        .toList();

    if (_logFile == null) {
      if (_pendingLines.length < 500) {
        _pendingLines.addAll(plainLines);
      }
      return;
    }
    _writeRaw('${plainLines.join('\n')}\n');
  }

  void _writeRaw(String text) {
    final file = _logFile;
    if (file == null) return;
    try {
      if (file.existsSync() && file.lengthSync() > _maxLogBytes) {
        final backup = File('${file.path}.old');
        if (backup.existsSync()) backup.deleteSync();
        file.renameSync(backup.path);
      }
      file.writeAsStringSync(text, mode: FileMode.append, flush: true);
    } catch (_) {}
  }
}

/// Shared structured logger for MyFarm (Farm Workstation, mobile clients,
/// and future Dart bots/robots).
class FarmLogger {
  final _FarmFileOutput _fileOutput = _FarmFileOutput();
  late final Logger _logger;

  FarmLogger() {
    _logger = Logger(
      filter: ProductionFilter(),
      printer: PrettyPrinter(
        methodCount: 0,
        errorMethodCount: 5,
        lineLength: 100,
        colors: false,
        printEmojis: true,
        dateTimeFormat: DateTimeFormat.onlyTimeAndSinceStart,
      ),
      output: MultiOutput([
        ConsoleOutput(),
        _fileOutput,
      ]),
    );
  }

  /// Attaches a persistent directory for `myfarm.log` and flushes any buffered
  /// startup log lines.
  void attachLogDir(String dirPath, {String fileName = 'myfarm.log'}) {
    _fileOutput.attachDir(dirPath, fileName: fileName);
  }

  File? get logFile => _fileOutput.logFile;

  void d(dynamic message, {Object? error, StackTrace? stackTrace}) =>
      _logger.d(message, error: error, stackTrace: stackTrace);

  void i(dynamic message, {Object? error, StackTrace? stackTrace}) =>
      _logger.i(message, error: error, stackTrace: stackTrace);

  void w(dynamic message, {Object? error, StackTrace? stackTrace}) =>
      _logger.w(message, error: error, stackTrace: stackTrace);

  void e(dynamic message, {Object? error, StackTrace? stackTrace}) =>
      _logger.e(message, error: error, stackTrace: stackTrace);
}

/// Global logger instance shared across `myfarm_shared` and `myfarm`.
final FarmLogger farmLog = FarmLogger();
