part of '../web_apis.dart';

/// `Event`, `CustomEvent`, `EventTarget`, `AbortController`,
/// `AbortSignal`.
const String _jsEvents = r'''
(function (host, internal, natives) {
  'use strict';
  const g = globalThis;
  const { define, DOMException, illegal, customInspect, reportError, cloneHooks, NOT_CLONED } = internal;
  const perf = g.performance;
  const setTimeout = g.setTimeout;
  const clearTimeout = g.clearTimeout;
  const WeakRefCtor = g.WeakRef;
  const FinalizationRegistryCtor = g.FinalizationRegistry;

  const NONE = 0;
  const AT_TARGET = 2;

  let eventAccess;
  class Event {
    #type;
    #bubbles;
    #cancelable;
    #composed;
    #target = null;
    #currentTarget = null;
    #phase = NONE;
    #defaultPrevented = false;
    #stopImmediate = false;
    #stopPropagation = false;
    #isTrusted = false;
    #dispatching = false;
    #timeStamp = perf.now();

    constructor(type, eventInitDict = undefined) {
      if (arguments.length === 0) {
        throw new TypeError("Failed to construct 'Event': 1 argument required, but only 0 present.");
      }
      const init = eventInitDict === undefined || eventInitDict === null ? {} : eventInitDict;
      this.#type = String(type);
      this.#bubbles = Boolean(init.bubbles);
      this.#cancelable = Boolean(init.cancelable);
      this.#composed = Boolean(init.composed);
    }
    get type() { return this.#type; }
    get target() { return this.#target; }
    get srcElement() { return this.#target; }
    get currentTarget() { return this.#currentTarget; }
    get eventPhase() { return this.#phase; }
    get bubbles() { return this.#bubbles; }
    get cancelable() { return this.#cancelable; }
    get composed() { return this.#composed; }
    get defaultPrevented() { return this.#defaultPrevented; }
    get isTrusted() { return this.#isTrusted; }
    get timeStamp() { return this.#timeStamp; }
    get returnValue() { return !this.#defaultPrevented; }
    set returnValue(value) { if (!value) this.preventDefault(); }
    get cancelBubble() { return this.#stopPropagation; }
    set cancelBubble(value) { if (value) this.#stopPropagation = true; }
    composedPath() { return this.#dispatching && this.#currentTarget !== null ? [this.#currentTarget] : []; }
    stopPropagation() { this.#stopPropagation = true; }
    stopImmediatePropagation() {
      this.#stopPropagation = true;
      this.#stopImmediate = true;
    }
    preventDefault() { if (this.#cancelable) this.#defaultPrevented = true; }
    [customInspect]() {
      return 'Event { type: ' + JSON.stringify(this.#type) + ', defaultPrevented: ' + this.#defaultPrevented + ' }';
    }
    static {
      eventAccess = {
        is: (value) => typeof value === 'object' && value !== null && #type in value,
        dispatching: (event) => event.#dispatching,
        begin(event, target, trusted) {
          event.#target = target;
          event.#currentTarget = target;
          event.#phase = AT_TARGET;
          event.#dispatching = true;
          event.#isTrusted = trusted;
        },
        end(event) {
          event.#currentTarget = null;
          event.#phase = NONE;
          event.#dispatching = false;
          event.#stopPropagation = false;
          event.#stopImmediate = false;
        },
        stopImmediate: (event) => event.#stopImmediate,
        defaultPrevented: (event) => event.#defaultPrevented,
      };
    }
  }
  ObjectDefine(Event, 'NONE', 0);
  ObjectDefine(Event, 'AT_TARGET', 2);
  ObjectDefine(Event, 'BUBBLING_PHASE', 3);
  ObjectDefine(Event, 'CAPTURING_PHASE', 1);
  function ObjectDefine(target, name, value) {
    Object.defineProperty(target, name, { value, enumerable: true });
  }
  Object.defineProperty(Event.prototype, Symbol.toStringTag, { value: 'Event', configurable: true });

  class CustomEvent extends Event {
    #detail;
    constructor(type, eventInitDict = undefined) {
      super(type, eventInitDict);
      const init = eventInitDict === undefined || eventInitDict === null ? {} : eventInitDict;
      this.#detail = init.detail === undefined ? null : init.detail;
    }
    get detail() { return this.#detail; }
  }
  Object.defineProperty(CustomEvent.prototype, Symbol.toStringTag, { value: 'CustomEvent', configurable: true });

  let dispatchTrusted;
  let isEventTarget;
  let hasAbortListeners;
  let onAbortListenersChanged;
  class EventTarget {
    #listeners = new Map();

    addEventListener(type, callback, options = undefined) {
      if (arguments.length < 2) {
        throw new TypeError("Failed to execute 'addEventListener' on 'EventTarget': 2 arguments required.");
      }
      if (callback === null || callback === undefined) return;
      if (typeof callback !== 'function' && typeof callback !== 'object') {
        throw new TypeError("Failed to execute 'addEventListener' on 'EventTarget': parameter 2 is not of type 'Object'.");
      }
      let capture = false;
      let once = false;
      let signal;
      if (typeof options === 'boolean') {
        capture = options;
      } else if (options !== undefined && options !== null) {
        capture = Boolean(options.capture);
        once = Boolean(options.once);
        signal = options.signal;
        if (signal !== undefined && signal !== null && !isAbortSignal(signal)) {
          throw new TypeError("Failed to execute 'addEventListener' on 'EventTarget': member signal is not of type AbortSignal.");
        }
      }
      if (signal !== undefined && signal !== null && signal.aborted) return;
      const key = String(type);
      let list = this.#listeners.get(key);
      if (list === undefined) {
        list = [];
        this.#listeners.set(key, list);
      }
      for (const entry of list) {
        if (entry.callback === callback && entry.capture === capture) return;
      }
      const entry = { callback, capture, once, removed: false, signal: null, onAbort: null };
      list.push(entry);
      if (key === 'abort' && list.length === 1 && isAbortSignal(this)) {
        onAbortListenersChanged(this);
      }
      if (signal !== undefined && signal !== null) {
        const onAbort = () => { this.#remove(key, entry); };
        entry.signal = signal;
        entry.onAbort = onAbort;
        addListener.call(signal, 'abort', onAbort, { once: true });
      }
    }

    removeEventListener(type, callback, options = undefined) {
      if (arguments.length < 2) {
        throw new TypeError("Failed to execute 'removeEventListener' on 'EventTarget': 2 arguments required.");
      }
      const capture = typeof options === 'boolean' ? options
        : options !== undefined && options !== null ? Boolean(options.capture) : false;
      const key = String(type);
      const list = this.#listeners.get(key);
      if (list === undefined) return;
      for (const entry of list) {
        if (entry.callback === callback && entry.capture === capture) {
          this.#remove(key, entry);
          return;
        }
      }
    }

    dispatchEvent(event) {
      if (!eventAccess.is(event)) {
        throw new TypeError("Failed to execute 'dispatchEvent' on 'EventTarget': parameter 1 is not of type 'Event'.");
      }
      if (eventAccess.dispatching(event)) {
        throw new DOMException("Failed to execute 'dispatchEvent' on 'EventTarget': The event is already being dispatched.", 'InvalidStateError');
      }
      return this.#dispatch(event, false);
    }

    #remove(key, entry) {
      entry.removed = true;
      if (entry.signal !== null) {
        const signal = entry.signal;
        const onAbort = entry.onAbort;
        entry.signal = null;
        entry.onAbort = null;
        removeListener.call(signal, 'abort', onAbort);
      }
      const list = this.#listeners.get(key);
      if (list === undefined) return;
      const index = list.indexOf(entry);
      if (index >= 0) {
        list.splice(index, 1);
        if (list.length === 0) {
          this.#listeners.delete(key);
          if (key === 'abort' && isAbortSignal(this)) {
            onAbortListenersChanged(this);
          }
        }
      }
    }

    #dispatch(event, trusted) {
      const list = this.#listeners.get(event.type);
      eventAccess.begin(event, this, trusted);
      try {
        if (list !== undefined) {
          for (const entry of list.slice()) {
            if (entry.removed) continue;
            if (entry.once) this.#remove(event.type, entry);
            try {
              if (typeof entry.callback === 'function') entry.callback.call(this, event);
              else if (typeof entry.callback.handleEvent === 'function') entry.callback.handleEvent(event);
            } catch (error) {
              reportError(error);
            }
            if (eventAccess.stopImmediate(event)) break;
          }
        }
      } finally {
        eventAccess.end(event);
      }
      return !eventAccess.defaultPrevented(event);
    }

    static {
      isEventTarget = (value) => typeof value === 'object' && value !== null && #listeners in value;
      dispatchTrusted = (target, event) => target.#dispatch(event, true);
      hasAbortListeners = (target) => {
        const list = target.#listeners.get('abort');
        return list !== undefined && list.length > 0;
      };
    }
  }
  Object.defineProperty(EventTarget.prototype, Symbol.toStringTag, { value: 'EventTarget', configurable: true });
  const addListener = EventTarget.prototype.addEventListener;
  const removeListener = EventTarget.prototype.removeEventListener;

  const dependentCleanup = typeof FinalizationRegistryCtor === 'function'
    ? new FinalizationRegistryCtor((held) => {
      for (const pair of held) {
        pair[0](pair[1]);
      }
    })
    : null;
  const timeoutCleanup = typeof FinalizationRegistryCtor === 'function'
    ? new FinalizationRegistryCtor((state) => {
      if (state.id !== null) {
        clearTimeout(state.id);
        state.id = null;
      }
      state.strong = null;
    })
    : null;

  let createSignal;
  let signalAbort;
  let isAbortSignal;
  let clearSignalTimeoutState;
  function armTimeoutSignal(state, signalRef, remaining) {
    if (remaining > 2147483647) {
      state.id = setTimeout(() => armTimeoutSignal(state, signalRef, remaining - 2147483647), 2147483647);
    } else {
      state.id = setTimeout(() => {
        const target = signalRef !== null ? signalRef.deref() : state.strong;
        state.id = null;
        state.strong = null;
        if (timeoutCleanup !== null) timeoutCleanup.unregister(state);
        if (target !== undefined && target !== null) {
          clearSignalTimeoutState(target);
          signalAbort(target, new DOMException('The operation was aborted due to timeout', 'TimeoutError'));
        }
      }, remaining);
    }
  }
  class AbortSignal extends EventTarget {
    #aborted = false;
    #reason = undefined;
    #onabort = null;
    #dependents = null;
    #sources = null;
    #depCleanupToken = null;
    #timeoutState = null;

    constructor(key = undefined) {
      if (key !== illegal) throw new TypeError('Illegal constructor');
      super();
    }
    get aborted() { return this.#aborted; }
    get reason() { return this.#reason; }
    throwIfAborted() { if (this.#aborted) throw this.#reason; }
    get onabort() { return this.#onabort; }
    set onabort(value) {
      if (this.#onabort !== null) this.removeEventListener('abort', this.#onabort);
      this.#onabort = typeof value === 'function' ? value : null;
      if (this.#onabort !== null) this.addEventListener('abort', this.#onabort);
    }
    #isObserved() {
      if (this.#aborted) return false;
      if (hasAbortListeners(this)) return true;
      if (this.#dependents !== null) {
        for (const entry of this.#dependents) {
          const dep = entry.ref !== null ? entry.ref.deref() : entry.strong;
          if (dep !== undefined && dep !== null && dep.#isObserved()) return true;
        }
      }
      return false;
    }
    #syncKeepAlive() {
      const observed = this.#isObserved();
      if (this.#timeoutState !== null) {
        this.#timeoutState.strong = observed && this.#timeoutState.id !== null ? this : null;
      }
      if (this.#sources !== null) {
        for (const pair of this.#sources) {
          pair[1].strong = observed ? this : null;
          pair[0].#syncKeepAlive();
        }
      }
    }
    #detachFromSources() {
      if (this.#sources === null) return;
      const sources = this.#sources;
      this.#sources = null;
      if (dependentCleanup !== null && this.#depCleanupToken !== null) {
        dependentCleanup.unregister(this.#depCleanupToken);
        this.#depCleanupToken = null;
      }
      for (const pair of sources) {
        const parent = pair[0];
        const entry = pair[1];
        entry.strong = null;
        if (parent.#dependents !== null) {
          const idx = parent.#dependents.indexOf(entry);
          if (idx >= 0) parent.#dependents.splice(idx, 1);
          if (parent.#dependents.length === 0) parent.#dependents = null;
        }
        parent.#syncKeepAlive();
      }
    }
    static abort(reason = undefined) {
      const signal = new AbortSignal(illegal);
      signalAbort(signal, reason);
      return signal;
    }
    static timeout(milliseconds) {
      if (arguments.length === 0) {
        throw new TypeError("Failed to execute 'timeout' on 'AbortSignal': 1 argument required, but only 0 present.");
      }
      const value = Number(milliseconds);
      if (!Number.isFinite(value)) {
        throw new TypeError("Failed to execute 'timeout' on 'AbortSignal': Value is not a finite number.");
      }
      const delay = Math.trunc(value);
      if (delay < 0 || delay > Number.MAX_SAFE_INTEGER) {
        throw new TypeError("Failed to execute 'timeout' on 'AbortSignal': Value is outside the 'unsigned long long' value range.");
      }
      const signal = new AbortSignal(illegal);
      const state = { id: null, strong: null };
      signal.#timeoutState = state;
      const signalRef = typeof WeakRefCtor === 'function' ? new WeakRefCtor(signal) : null;
      if (signalRef === null) state.strong = signal;
      if (timeoutCleanup !== null) {
        timeoutCleanup.register(signal, state, state);
      }
      armTimeoutSignal(state, signalRef, delay);
      return signal;
    }
    static any(signals) {
      const list = Array.from(signals);
      const result = new AbortSignal(illegal);
      for (const signal of list) {
        if (!isAbortSignal(signal)) {
          throw new TypeError("Failed to execute 'any' on 'AbortSignal': parameter 1 is not of type 'AbortSignal'.");
        }
      }
      for (const signal of list) {
        if (signal.aborted) {
          signalAbort(result, signal.reason);
          return result;
        }
      }
      const unique = new Set(list);
      const sources = [];
      const cleanupHeld = [];
      const hasWeak = typeof WeakRefCtor === 'function';
      for (const parent of unique) {
        const entry = {
          ref: hasWeak ? new WeakRefCtor(result) : null,
          strong: hasWeak ? null : result,
        };
        if (parent.#dependents === null) parent.#dependents = [];
        parent.#dependents.push(entry);
        sources.push([parent, entry]);
        if (dependentCleanup !== null) {
          const removeFromParent = (e) => {
            if (parent.#dependents !== null) {
              const idx = parent.#dependents.indexOf(e);
              if (idx >= 0) parent.#dependents.splice(idx, 1);
              if (parent.#dependents.length === 0) parent.#dependents = null;
            }
            parent.#syncKeepAlive();
          };
          cleanupHeld.push([removeFromParent, entry]);
        }
      }
      result.#sources = sources;
      if (dependentCleanup !== null && cleanupHeld.length > 0) {
        const token = {};
        result.#depCleanupToken = token;
        dependentCleanup.register(result, cleanupHeld, token);
      }
      return result;
    }
    [customInspect]() {
      return 'AbortSignal { aborted: ' + this.#aborted + ' }';
    }
    static {
      isAbortSignal = (value) => typeof value === 'object' && value !== null && #aborted in value;
      createSignal = () => new AbortSignal(illegal);
      clearSignalTimeoutState = (signal) => { signal.#timeoutState = null; };
      onAbortListenersChanged = (signal) => { signal.#syncKeepAlive(); };
      signalAbort = (signal, reason) => {
        if (signal.#aborted) return;
        const resolvedReason = reason === undefined
          ? new DOMException('signal is aborted without reason', 'AbortError')
          : reason;
        const toNotify = [];
        const mark = (target) => {
          if (target.#aborted) return;
          target.#aborted = true;
          target.#reason = resolvedReason;
          if (target.#timeoutState !== null) {
            const st = target.#timeoutState;
            target.#timeoutState = null;
            if (st.id !== null) {
              clearTimeout(st.id);
              st.id = null;
            }
            st.strong = null;
            if (timeoutCleanup !== null) timeoutCleanup.unregister(st);
          }
          target.#detachFromSources();
          const deps = target.#dependents;
          target.#dependents = null;
          toNotify.push(target);
          if (deps !== null) {
            for (const entry of deps) {
              const dep = entry.ref !== null ? entry.ref.deref() : entry.strong;
              entry.strong = null;
              if (dep !== undefined && dep !== null && !dep.#aborted) {
                mark(dep);
              }
            }
          }
        };
        mark(signal);
        for (const target of toNotify) {
          dispatchTrusted(target, new Event('abort'));
        }
      };
    }
  }
  Object.defineProperty(AbortSignal.prototype, Symbol.toStringTag, { value: 'AbortSignal', configurable: true });

  class AbortController {
    #signal = createSignal();
    get signal() { return this.#signal; }
    abort(reason = undefined) { signalAbort(this.#signal, reason); }
    [customInspect]() {
      return 'AbortController { signal: ' + this.#signal[customInspect]() + ' }';
    }
  }
  Object.defineProperty(AbortController.prototype, Symbol.toStringTag, { value: 'AbortController', configurable: true });

  cloneHooks.push((value) => {
    if (eventAccess.is(value) || isEventTarget(value)) {
      throw new DOMException('An object could not be cloned.', 'DataCloneError');
    }
    return NOT_CLONED;
  });

  Object.assign(internal, { Event, EventTarget, isAbortSignal, signalAbort, createSignal, dispatchTrusted });

  define(g, 'Event', Event);
  define(g, 'CustomEvent', CustomEvent);
  define(g, 'EventTarget', EventTarget);
  define(g, 'AbortController', AbortController);
  define(g, 'AbortSignal', AbortSignal);
})
''';
