part of '../web_apis.dart';

/// `fetch`. The network itself is performed by the Dart host; JS owns the
/// request/response objects and the back-pressured body stream.
const String _jsFetch = r'''
(function (host, internal, natives) {
  'use strict';
  const g = globalThis;
  const {
    define, Request, requestState, consumeBody, createResponse, createHeaders, headersList,
    createReadableStream, controllerEnqueue, controllerClose, controllerError, makeReadable,
    getReadable, readableCancel,
  } = internal;

  const pending = new Map();
  let nextId = 1;

  function networkError(message) {
    return new TypeError('Failed to fetch: ' + message);
  }
  function cleanup(entry) {
    pending.delete(entry.id);
    if (entry.onAbort !== null) {
      entry.signal.removeEventListener('abort', entry.onAbort);
      entry.onAbort = null;
    }
  }

  function fetch(input, init = undefined) {
    let request;
    try {
      request = new Request(input, init);
    } catch (error) {
      return Promise.reject(error);
    }
    // Read all fields from Request's private state slot rather than mutable
    // Request.prototype getters so untrusted JS cannot spoof method/url/redirect.
    const state = requestState(request);
    const signal = state.signal;
    const reqUrl = state.url;
    const reqMethod = state.method;
    const reqRedirect = state.redirect;
    const reqHeaders = headersList(state.headers).map((header) => [header[0], header[1]]);
    const reqBodyStream = state.body !== null && state.body.stream !== null
      ? getReadable(state.body.stream)
      : null;
    return new Promise((resolve, reject) => {
      if (signal.aborted) {
        if (reqBodyStream !== null && reqBodyStream.state === 'readable') {
          readableCancel(reqBodyStream, signal.reason).catch(() => {});
        }
        reject(signal.reason);
        return;
      }
      const entry = {
        id: nextId++, resolve, reject, signal, controller: null, pull: null,
        settled: false, onAbort: null, ended: false, started: false,
      };
      entry.onAbort = () => {
        const reason = entry.signal.reason;
        if (entry.started) {
          host.abort(entry.id);
        } else if (reqBodyStream !== null && reqBodyStream.state === 'readable') {
          readableCancel(reqBodyStream, reason).catch(() => {});
        }
        const pull = entry.pull;
        entry.pull = null;
        if (!entry.settled) {
          entry.settled = true;
          reject(reason);
        } else if (entry.controller !== null) {
          controllerError(entry.controller, reason);
        }
        if (pull !== null) pull.reject(reason);
        cleanup(entry);
      };
      signal.addEventListener('abort', entry.onAbort, { once: true });
      const begin = (bytes) => {
        if (entry.settled || entry.signal.aborted) {
          if (!entry.settled) {
            entry.settled = true;
            reject(entry.signal.reason);
          }
          cleanup(entry);
          return;
        }
        entry.started = true;
        pending.set(entry.id, entry);
        host.start(entry.id, reqUrl, reqMethod, reqHeaders, bytes, reqRedirect);
      };
      const body = state.body === null
        ? Promise.resolve(null)
        : consumeBody(state, 'arrayBuffer').then((buffer) => new Uint8Array(buffer));
      body.then(begin).catch((error) => {
        if (!entry.settled) {
          entry.settled = true;
          reject(networkError(String(error)));
        }
        cleanup(entry);
      });
    });
  }

  function onResponse(id, status, statusText, headers, url, redirected) {
    const entry = pending.get(id);
    if (entry === undefined) return;
    let impl;
    impl = createReadableStream(() => undefined, () => {
      if (entry.ended) return undefined;
      // Resolved by the next onChunk / onEnd / onError: one host read per pull.
      return new Promise((resolve, reject) => {
        entry.pull = { resolve, reject };
        host.pull(id);
      });
    }, () => {
      host.cancel(id);
      cleanup(entry);
      return undefined;
    });
    entry.controller = impl.controller;
    const list = headers.map((header) => [String(header[0]).toLowerCase(), String(header[1])]);
    entry.settled = true;
    entry.resolve(createResponse({
      url, status, statusText,
      headers: createHeaders(list, 'immutable'),
      body: { source: null, stream: makeReadable(impl), length: null, type: null },
      bodyUsed: false, type: 'basic', redirected,
    }));
  }

  function onChunk(id, bytes) {
    const entry = pending.get(id);
    if (entry === undefined) return;
    const pull = entry.pull;
    entry.pull = null;
    controllerEnqueue(entry.controller, bytes);
    if (pull !== null) pull.resolve(undefined);
  }

  function onEnd(id) {
    const entry = pending.get(id);
    if (entry === undefined) return;
    entry.ended = true;
    const pull = entry.pull;
    entry.pull = null;
    controllerClose(entry.controller);
    if (pull !== null) pull.resolve(undefined);
    cleanup(entry);
  }

  function onError(id, message) {
    const entry = pending.get(id);
    if (entry === undefined) return;
    const error = networkError(message);
    const pull = entry.pull;
    entry.pull = null;
    if (!entry.settled) {
      entry.settled = true;
      entry.reject(error);
    } else if (entry.controller !== null) {
      controllerError(entry.controller, error);
    }
    if (pull !== null) pull.reject(error);
    cleanup(entry);
  }

  define(g, 'fetch', fetch);

  return { onResponse, onChunk, onEnd, onError };
})
''';
