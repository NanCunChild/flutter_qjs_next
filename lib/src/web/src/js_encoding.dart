part of '../web_apis.dart';

/// `TextEncoder` and `TextDecoder` (UTF-8 only), backed by the
/// native UTF-8 helpers.
const String _jsEncoding = r'''
(function (host, internal, natives) {
  'use strict';
  const g = globalThis;
  const { define, bufferSourceBytes, typedArrayTag } = internal;

  class TextEncoder {
    get encoding() { return 'utf-8'; }
    encode(input = '') { return natives.utf8Encode(String(input)); }
    encodeInto(source, destination) {
      if (typedArrayTag(destination) !== 'Uint8Array') {
        throw new TypeError("Failed to execute 'encodeInto' on 'TextEncoder': parameter 2 is not of type 'Uint8Array'.");
      }
      const result = natives.utf8EncodeInto(String(source), destination);
      return { read: result[0], written: result[1] };
    }
  }
  Object.defineProperty(TextEncoder.prototype, Symbol.toStringTag, { value: 'TextEncoder', configurable: true });

  // Only UTF-8 is supported; every label for it is accepted.
  const UTF8_LABELS = new Set(['unicode-1-1-utf-8', 'unicode11utf8', 'unicode20utf8', 'utf-8', 'utf8', 'x-unicode20utf8']);

  // Bytes at the end that are a prefix of a longer sequence, kept for the next
  // chunk in streaming mode.
  function incompleteTail(bytes) {
    const length = bytes.length;
    for (let back = 1; back <= 3 && back <= length; back++) {
      const byte = bytes[length - back];
      if (byte < 0x80) return 0;
      if (byte >= 0xc0) {
        if (byte < 0xc2 || byte > 0xf4) return 0;
        const needed = byte < 0xe0 ? 2 : byte < 0xf0 ? 3 : 4;
        if (needed <= back) return 0;
        if (back >= 2) {
          const next = bytes[length - back + 1];
          if ((byte === 0xe0 && next < 0xa0) ||
            (byte === 0xed && next > 0x9f) ||
            (byte === 0xf0 && next < 0x90) ||
            (byte === 0xf4 && next > 0x8f)) {
            return 0;
          }
        }
        return back;
      }
    }
    return 0;
  }

  class TextDecoder {
    #fatal;
    #ignoreBOM;
    #pending = null;
    #bomSeen = false;

    constructor(label = 'utf-8', options = undefined) {
      const key = String(label).trim().toLowerCase();
      if (!UTF8_LABELS.has(key)) {
        throw new RangeError("Failed to construct 'TextDecoder': The encoding label provided ('" + label + "') is invalid.");
      }
      const init = options === undefined || options === null ? {} : options;
      this.#fatal = Boolean(init.fatal);
      this.#ignoreBOM = Boolean(init.ignoreBOM);
    }
    get encoding() { return 'utf-8'; }
    get fatal() { return this.#fatal; }
    get ignoreBOM() { return this.#ignoreBOM; }

    decode(input = undefined, options = undefined) {
      const stream = options === undefined || options === null ? false : Boolean(options.stream);
      let bytes;
      if (input === undefined) {
        bytes = new Uint8Array(0);
      } else {
        bytes = bufferSourceBytes(input);
        if (bytes === null) {
          throw new TypeError("Failed to execute 'decode' on 'TextDecoder': parameter 1 is not of type 'BufferSource'.");
        }
      }
      let nextPending = null;
      let nextBomSeen = this.#bomSeen;
      if (this.#pending !== null) {
        const merged = new Uint8Array(this.#pending.length + bytes.length);
        merged.set(this.#pending);
        merged.set(bytes, this.#pending.length);
        bytes = merged;
      }
      if (!this.#ignoreBOM && !nextBomSeen) {
        if (bytes.length >= 3) {
          if (bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) bytes = bytes.subarray(3);
          nextBomSeen = true;
        } else if (stream && bytes.length > 0 &&
          (bytes[0] === 0xef && (bytes.length < 2 || bytes[1] === 0xbb))) {
          this.#pending = bytes.slice();
          return '';
        } else if (bytes.length > 0) {
          nextBomSeen = true;
        }
      }
      if (stream) {
        const tail = incompleteTail(bytes);
        if (tail > 0) {
          nextPending = bytes.slice(bytes.length - tail);
          bytes = bytes.subarray(0, bytes.length - tail);
        }
      }
      try {
        const text = natives.utf8Decode(bytes, this.#fatal);
        if (stream) {
          this.#pending = nextPending;
          this.#bomSeen = nextBomSeen;
        } else {
          this.#pending = null;
          this.#bomSeen = false;
        }
        return text;
      } catch (error) {
        this.#pending = null;
        this.#bomSeen = false;
        throw error;
      }
    }
  }
  Object.defineProperty(TextDecoder.prototype, Symbol.toStringTag, { value: 'TextDecoder', configurable: true });

  Object.assign(internal, { TextEncoder, TextDecoder });

  define(g, 'TextEncoder', TextEncoder);
  define(g, 'TextDecoder', TextDecoder);
})
''';
