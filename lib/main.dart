import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app/app.dart';
import 'app/app_bootstrap.dart';

void _logGlobalError({
  required String source,
  required Object error,
  StackTrace? stackTrace,
  bool fatal = false,
}) {
  final payload = <String, dynamic>{
    'tag': 'BOXMATCH_ERROR',
    'source': source,
    'fatal': fatal,
    'errorType': error.runtimeType.toString(),
    'message': error.toString(),
    'stackTrace': stackTrace?.toString(),
    'ts': DateTime.now().toIso8601String(),
  };
  final line = jsonEncode(payload);
  debugPrint(line);
  developer.log(line, name: 'BOXMATCH_ERROR');
}

Future<void> main() async {
  await runZonedGuarded<Future<void>>(
    () async {
      WidgetsFlutterBinding.ensureInitialized();

      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        _logGlobalError(
          source: 'flutter_error',
          error: details.exception,
          stackTrace: details.stack,
          fatal: true,
        );
      };

      PlatformDispatcher.instance.onError = (error, stack) {
        _logGlobalError(
          source: 'platform_dispatcher',
          error: error,
          stackTrace: stack,
          fatal: true,
        );
        return true;
      };

      try {
        final dependencies = await bootstrapApp();
        runApp(BoxmatchApp(dependencies: dependencies));
      } catch (_) {
        runApp(
          const MaterialApp(
            home: Scaffold(
              body: Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'BoxMatch is temporarily unavailable. Please reload to retry.\n服務暫時無法使用，請重新載入。',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
        );
      }
    },
    (error, stack) {
      _logGlobalError(
        source: 'run_zoned_guarded',
        error: error,
        stackTrace: stack,
        fatal: true,
      );
    },
  );
}
