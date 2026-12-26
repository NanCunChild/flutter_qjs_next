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

  /// Iterative traversal with an explicit work stack + identity visited set so
  /// arbitrarily deep or cyclic graphs cannot overflow the Dart call stack.
  static void _callRecursive(dynamic root, void Function(JsRef) cb) {
    if (root == null ||
        root is num ||
        root is bool ||
        root is String ||
        root is TypedData) {
      return;
    }
    if (root is JsRef) {
      cb(root);
      return;
    }
    if (root is List && _flatListFastPath(root, cb)) {
      return;
    }
    if (root is! List && root is! Map) {
      return;
    }
    final seen = Set<Object>.identity();
    final work = <dynamic>[root];
    while (work.isNotEmpty) {
      final obj = work.removeLast();
      if (obj == null ||
          obj is num ||
          obj is bool ||
          obj is String ||
          obj is TypedData) {
        continue;
      }
      if (obj is JsRef) {
        if (seen.add(obj)) cb(obj);
        continue;
      }
      if (obj is List) {
        if (!seen.add(obj)) continue;
        final len = obj.length;
        for (var i = len - 1; i >= 0; i--) {
          final item = obj[i];
          if (item != null &&
              item is! num &&
              item is! bool &&
              item is! String &&
              item is! TypedData) {
            work.add(item);
          }
        }
      } else if (obj is Map) {
        if (!seen.add(obj)) continue;
        for (final value in obj.values) {
          if (value != null &&
              value is! num &&
              value is! bool &&
              value is! String &&
              value is! TypedData) {
            work.add(value);
          }
        }
      }
    }
  }
}

/// Fast path for the overwhelmingly common top-level case of [JsRef]
/// recursion (host-callback argument lists of primitives): when [list] holds
/// no nested List/Map and at most one [JsRef], no element can be visited twice,
/// so the identity `Set` used for cycle/duplicate suppression is unnecessary.
/// Returns false (having touched nothing) when the general path is needed.
bool _flatListFastPath(List<dynamic> list, void Function(JsRef) cb) {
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

/// Package-internal eval flag constants.
const int kJsEvalFlagGlobal = 0 << 0;
const int kJsEvalFlagModule = 1 << 0;

class JSChannelType {
  static const method = 0;
  static const module = 1;
  static const promiseTrack = 2;
}

class JSProp {
  static const configurable = (1 << 0);
  static const writable = (1 << 1);
  static const enumerable = (1 << 2);
  static const cWE = (configurable | writable | enumerable);
}

/// Flags for [jsGetOwnPropertyNames] (`JS_GPN_*`).
class JSGPN {
  static const stringMask = (1 << 0);
  static const symbolMask = (1 << 1);
  static const privateMask = (1 << 2);
  static const enumOnly = (1 << 4);
}

class JSTag {
  static const first = -9; /* first negative tag */
  static const bigInt = -9;
  static const symbol = -8;
  static const string = -7;
  static const stringRope = -6; /* string concatenation result */
  static const module = -3; /* used internally */
  static const functionBytecode = -2; /* used internally */
  static const object = -1;

  static const intTag = 0;
  static const boolTag = 1;
  static const nullTag = 2;
  static const undefined = 3;
  static const uninitialized = 4;
  static const catchOffset = 5;
  static const exception = 6;
  static const shortBigInt = 7;
  static const float64 = 8;
}

abstract base class JSValue extends Opaque {}

abstract base class JSContext extends Opaque {}

abstract base class JSRuntime extends Opaque {}

abstract base class JSPropertyEnum extends Opaque {}

abstract base class JSInterruptHandleOpaque extends Opaque {}

abstract base class JSModuleSlotOpaque extends Opaque {}
