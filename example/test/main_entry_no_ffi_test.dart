import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Resolves the package root directory whether `flutter test` is invoked from
/// `example/` or the repository root.
Directory _packageRoot() {
  final cwd = Directory.current;
  if (File('${cwd.path}/lib/flutter_qjs_next.dart').existsSync()) {
    return cwd;
  }
  final parent = cwd.parent;
  if (File('${parent.path}/lib/flutter_qjs_next.dart').existsSync()) {
    return parent;
  }
  throw StateError('Cannot locate package root from ${cwd.path}');
}

Set<String> _extractExportedShowNames(String source) {
  final names = <String>{};
  final exportRe = RegExp(
    r"export\s+'[^']+'\s+show\s+([\s\S]*?);",
    multiLine: true,
  );
  for (final match in exportRe.allMatches(source)) {
    for (final raw in match.group(1)!.split(',')) {
      final name = raw.trim();
      if (name.isNotEmpty) names.add(name);
    }
  }
  // Top-level declarations defined directly in the entrypoint file.
  final topLevelFnRe = RegExp(
    r'^[A-Za-z_][A-Za-z0-9_<>, ?]*\s+([a-zA-Z][a-zA-Z0-9_]*)\s*\(',
    multiLine: true,
  );
  for (final match in topLevelFnRe.allMatches(source)) {
    names.add(match.group(1)!);
  }
  return names;
}

/// Scans ALL public member headers inside [className] in [source] and returns
/// any lines referencing `dart:ffi` types.
List<String> _findPublicFfiSignaturesInClass(String source, String className) {
  final lines = source.split('\n');
  final ffiTypeRe = RegExp(
    r'\b(Pointer|NativeType|Opaque|Struct|Union|DynamicLibrary|'
    r'NativeFunction|JSRuntime|JSContext|JSValue|JSInterruptHandleOpaque)\b',
  );
  final classStartRe = RegExp(
    '^\\s*(?:abstract\\s+)?(?:base\\s+|final\\s+|interface\\s+|sealed\\s+)?class\\s+$className\\b',
  );
  var inClass = false;
  var braceDepth = 0;
  final violations = <String>[];

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();
    if (!inClass) {
      if (classStartRe.hasMatch(line)) {
        inClass = true;
        braceDepth = '{'.allMatches(line).length - '}'.allMatches(line).length;
      }
      continue;
    }

    // Track class-level member declarations (depth == 1).
    if (braceDepth == 1) {
      if (trimmed.isEmpty || trimmed.startsWith('//')) {
        // Skip comments and blank lines.
      } else if (trimmed.startsWith('@')) {
        // Consume multi-line annotation arguments until parentheses balance.
        var parenDepth =
            '('.allMatches(trimmed).length - ')'.allMatches(trimmed).length;
        while (parenDepth > 0 && i + 1 < lines.length) {
          i++;
          final next = lines[i].trim();
          parenDepth +=
              '('.allMatches(next).length - ')'.allMatches(next).length;
        }
        continue;
      } else if (!trimmed.startsWith('}')) {
        // Collect full member header up to `{`, `=>`, or `;`, tracking braces.
        final startLine = i + 1;
        final headerBuf = StringBuffer(trimmed);
        var j = i;
        while (!headerBuf.toString().contains('{') &&
            !headerBuf.toString().contains('=>') &&
            !headerBuf.toString().contains(';') &&
            j + 1 < lines.length) {
          j++;
          headerBuf.write(' ${lines[j].trim()}');
        }
        final header = headerBuf.toString();
        final sigPart = header.split(RegExp(r'\{|=>|;')).first.trim();
        final sigNoGenerics = sigPart.replaceAll(RegExp(r'<[^>]*>'), '');
        final isPrivate = RegExp(
          r'(?:^|\s)_[A-Za-z0-9_]+(?:\s*\(|\s*$|(?:\s*=))',
        ).hasMatch(sigNoGenerics.split('(').first.trim());
        if (!isPrivate && ffiTypeRe.hasMatch(sigPart)) {
          violations.add('$className:$startLine: $sigPart');
        }
        for (var k = i; k <= j; k++) {
          braceDepth +=
              '{'.allMatches(lines[k]).length - '}'.allMatches(lines[k]).length;
        }
        i = j;
        if (braceDepth <= 0) {
          inClass = false;
        }
        continue;
      }
    }

    braceDepth += '{'.allMatches(line).length - '}'.allMatches(line).length;
    if (braceDepth <= 0) {
      inClass = false;
    }
  }
  return violations;
}

void main() {
  final root = _packageRoot();

  test('lib/ exposes only flutter_qjs_next.dart and diagnostics.dart', () {
    final libDir = Directory('${root.path}/lib');
    final topLevelNames = libDir
        .listSync()
        .map((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last)
        .toSet();
    expect(
      topLevelNames,
      {'flutter_qjs_next.dart', 'diagnostics.dart', 'fix_data.yaml', 'src'},
    );
  });

  test('no Dart file under lib/ carries leftover @Deprecated annotations', () {
    final libDir = Directory('${root.path}/lib');
    final hits = <String>[];
    for (final entity in libDir.listSync(recursive: true)) {
      if (entity is File && entity.path.endsWith('.dart')) {
        final content = entity.readAsStringSync();
        if (content.contains('@Deprecated')) {
          hits.add(entity.path);
        }
      }
    }
    expect(hits, isEmpty, reason: 'Leftover @Deprecated found in: $hits');
  });

  test(
    'flutter_qjs_next.dart exports exact 28 canonical symbols with zero dart:ffi',
    () {
      final mainEntry = File(
        '${root.path}/lib/flutter_qjs_next.dart',
      ).readAsStringSync();

      expect(mainEntry.contains("import 'dart:ffi'"), isFalse);
      expect(mainEntry.contains("export 'dart:ffi'"), isFalse);
      expect(mainEntry.contains("package:ffi/"), isFalse);

      final exported = _extractExportedShowNames(mainEntry);
      const expectedMainSymbols = <String>{
        'createJsRuntime',
        'JsRuntime',
        'QuickJsRuntime',
        'JsIsolateRuntime',
        'JsEvalMode',
        'JsError',
        'JsErrorCode',
        'JsInvokable',
        'JsRef',
        'JsInterruptHandle',
        'JsInterruptReason',
        'JsResourceUsage',
        'JsMemoryUsage',
        'JsRuntimePool',
        'JsRuntimePoolConfig',
        'JsResetMode',
        'JsModuleBundle',
        'JsWebApis',
        'JsWebModule',
        'JsFetchOptions',
        'JsFetchRequest',
        'JsFetchResponse',
        'JsFetchHandler',
        'JsLogger',
        'JsLogLevel',
        'JsLogHandler',
        'kDefaultJsMemoryLimit',
        'kDefaultJsStackSize',
      };
      expect(exported, expectedMainSymbols);
      expect(exported.length, 28);
    },
  );

  test(
    'no public signature of any main-entry class leaks dart:ffi types',
    () {
      const mainEntryClasses = <String>{
        'JsRuntime',
        'QuickJsRuntime',
        'JsIsolateRuntime',
        'JsError',
        'JsErrorCode',
        'JsInvokable',
        'JsRef',
        'JsInterruptHandle',
        'JsResourceUsage',
        'JsMemoryUsage',
        'JsRuntimePool',
        'JsRuntimePoolConfig',
        'JsModuleBundle',
        'JsLogger',
        'JsWebApis',
        'JsWebModule',
        'JsFetchOptions',
        'JsFetchRequest',
        'JsFetchResponse',
      };

      final srcDir = Directory('${root.path}/lib/src');
      final dartFiles = srcDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

      final foundClasses = <String>{};
      final allViolations = <String>[];
      for (final file in dartFiles) {
        final source = file.readAsStringSync();
        for (final className in mainEntryClasses) {
          final classRe = RegExp(
            '^\\s*(?:abstract\\s+)?(?:base\\s+|final\\s+|interface\\s+|sealed\\s+)?class\\s+$className\\b',
            multiLine: true,
          );
          if (classRe.hasMatch(source)) {
            foundClasses.add(className);
            allViolations.addAll(
              _findPublicFfiSignaturesInClass(source, className),
            );
          }
        }
      }
      expect(
        foundClasses,
        mainEntryClasses,
        reason:
            'Missing main-entry class declarations under lib/src/**/*.dart: '
            '${mainEntryClasses.difference(foundClasses)}',
      );
      expect(
        allViolations,
        isEmpty,
        reason: 'Main-entry public signatures must not expose dart:ffi:\n'
            '${allViolations.join('\n')}',
      );
    },
  );

  test(
    'diagnostics.dart exports exact 12 symbols with zero overlap with main entry',
    () {
      final mainEntry = File(
        '${root.path}/lib/flutter_qjs_next.dart',
      ).readAsStringSync();
      final diagEntry = File(
        '${root.path}/lib/diagnostics.dart',
      ).readAsStringSync();
      final mainExported = _extractExportedShowNames(mainEntry);
      final diagExported = _extractExportedShowNames(diagEntry);
      const expectedDiagSymbols = <String>{
        'JsNativeHeapUsage',
        'readNativeHeapUsage',
        'trimNativeHeap',
        'JsBridgeStats',
        'readBridgeStatsReport',
        'resetBridgeStats',
        'JsTypedArrayTransfer',
        'JsTypedArrayKind',
        'QuickJsRuntimeDiagnostics',
        'jsAllocBuffer',
        'jsFreeBuffer',
        'jsMemcpy',
      };
      expect(diagExported, expectedDiagSymbols);
      expect(diagExported.length, 12);
      expect(
        mainExported.intersection(diagExported),
        isEmpty,
        reason: 'flutter_qjs_next.dart and diagnostics.dart must be disjoint',
      );
    },
  );
}
