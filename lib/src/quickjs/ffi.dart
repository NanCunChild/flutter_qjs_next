/*
 * @Description: ffi
 * @Author: ekibun
 * @Date: 2020-09-19 10:29:04
 * @LastEditors: ekibun
 * @LastEditTime: 2020-12-02 11:14:35
 */
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show protected;

import '../eval_mode.dart' show resolveCallTimeoutMs;

part 'ffi_bindings.dart';
part 'ffi_fast_frame.dart';
part 'ffi_interrupt_handle.dart';
part 'ffi_library.dart';
part 'ffi_metrics.dart';
part 'ffi_runtime_opaque.dart';
part 'ffi_typed_array_transfer.dart';

extension ListFirstWhere<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T) test) {
    try {
      return firstWhere(test);
    } on StateError {
      return null;
    }
  }
}

/// Reference-counted base class for Dart handles backed by native QuickJS
/// values (such as [JsInvokable]).
///
/// Use [dup] and [free] to retain or release references manually, or
/// [dupRecursive] / [freeRecursive] to walk nested `List` and `Map` values.
abstract class JsRef {
  int _refCount = 0;
  int? _runtimeRefId;

  void dup() {
    _refCount++;
  }

  void free() {
    _refCount--;
    if (_refCount < 0) destroy();
  }

  /// Releases the underlying native resource once the reference count drops
  /// below zero. Subclass hook — external callers should use `dispose()` or
  /// [free] instead of calling this directly.
  @protected
  void destroy();

  static void freeRecursive(dynamic obj) {
    // Static tear-offs are canonical constants (no closure per call).
    _callRecursive(obj, _freeRef);
  }

  static void dupRecursive(dynamic obj) {
    _callRecursive(obj, _dupRef);
  }

  static void _freeRef(JsRef ref) => ref.free();
  static void _dupRef(JsRef ref) => ref.dup();

  static void _callRecursive(
    dynamic obj,
    void Function(JsRef) cb, [
    Set<Object>? cache,
  ]) {
    if (obj == null ||
        obj is num ||
        obj is bool ||
        obj is String ||
        obj is TypedData) {
      return;
    }
    if (obj is JsRef) {
      if (cache != null && !cache.add(obj)) return;
      cb(obj);
      return;
    }
    if (obj is List) {
      if (cache == null && _flatListFastPath(obj, cb)) return;
      cache ??= Set<Object>.identity();
      if (!cache.add(obj)) return;
      final len = obj.length;
      for (var i = 0; i < len; i++) {
        _callRecursive(obj[i], cb, cache);
      }
      return;
    }
    if (obj is Map) {
      cache ??= Set<Object>.identity();
      if (!cache.add(obj)) return;
      for (final value in obj.values) {
        _callRecursive(value, cb, cache);
      }
    }
  }
}

/// Fast path for the overwhelmingly common top-level case of [JsRef]
/// recursion (host-callback argument lists of primitives): when [list] holds
/// no nested List/Map and at most one [JsRef], no element can be visited twice,
/// so the identity `Set` used for cycle/duplicate suppression is unnecessary.
/// Returns false (having touched nothing) when the general path is needed.
bool _flatListFastPath(List list, void Function(JsRef) cb) {
  final len = list.length;
  JsRef? single;
  for (var i = 0; i < len; i++) {
    final e = list[i];
    if (e == null || e is num || e is bool || e is String || e is TypedData) {
      continue;
    }
    if (e is JsRef) {
      if (single != null) return false;
      single = e;
      continue;
    }
    if (e is List || e is Map) return false;
  }
  if (single != null) cb(single);
  return true;
}

/// Package-internal accessor for [JsRef]'s runtime table id.
int? jsRefRuntimeId(JsRef ref) => ref._runtimeRefId;

abstract class JSRefLeakable {}

/// Package-internal eval flag constants.
const int kJsEvalFlagGlobal = 0 << 0;
const int kJsEvalFlagModule = 1 << 0;

class JSChannelType {
  static const METHON = 0;
  static const MODULE = 1;
  static const PROMISE_TRACK = 2;
  static const FREE_OBJECT = 3;
}

class JSProp {
  static const CONFIGURABLE = (1 << 0);
  static const WRITABLE = (1 << 1);
  static const ENUMERABLE = (1 << 2);
  static const C_W_E = (CONFIGURABLE | WRITABLE | ENUMERABLE);
}

/// Flags for [jsGetOwnPropertyNames] (`JS_GPN_*`).
class JSGPN {
  static const STRING_MASK = (1 << 0);
  static const SYMBOL_MASK = (1 << 1);
  static const PRIVATE_MASK = (1 << 2);
  static const ENUM_ONLY = (1 << 4);
}

class JSTag {
  static const FIRST = -9; /* first negative tag */
  static const BIG_INT = -9;
  static const SYMBOL = -8;
  static const STRING = -7;
  static const STRING_ROPE = -6; /* string concatenation result */
  static const MODULE = -3; /* used internally */
  static const FUNCTION_BYTECODE = -2; /* used internally */
  static const OBJECT = -1;

  static const INT = 0;
  static const BOOL = 1;
  static const NULL = 2;
  static const UNDEFINED = 3;
  static const UNINITIALIZED = 4;
  static const CATCH_OFFSET = 5;
  static const EXCEPTION = 6;
  static const SHORT_BIG_INT = 7;
  static const FLOAT64 = 8;
}

abstract base class JSValue extends Opaque {}

abstract base class JSContext extends Opaque {}

abstract base class JSRuntime extends Opaque {}

abstract base class JSPropertyEnum extends Opaque {}

abstract base class JSInterruptHandleOpaque extends Opaque {}

abstract base class JSModuleSlotOpaque extends Opaque {}
