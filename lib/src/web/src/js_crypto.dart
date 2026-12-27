part of '../web_apis.dart';

/// `crypto.subtle`: SHA digests and HMAC only.
///
/// Every other algorithm rejects with `NotSupportedError`.
const String _jsCrypto = r'''
(function (host, internal, natives) {
  'use strict';
  const g = globalThis;
  const { define, DOMException, illegal, bufferSourceBytes, customInspect, Crypto, cloneHooks, NOT_CLONED } = internal;
  const btoa = g.btoa;
  const atob = g.atob;
  const cryptoInstance = g.crypto;
  const getRandomValues = Crypto.prototype.getRandomValues;
  const Uint8ArrayCtor = Uint8Array;
  const ReflectApply = Reflect.apply;
  const abSlice = ArrayBuffer.prototype.slice;
  const TypedArrayPrototype = Object.getPrototypeOf(Uint8Array.prototype);
  const taSubarray = TypedArrayPrototype.subarray;
  const taSlice = TypedArrayPrototype.slice;

  const HASHES = new Set(['SHA-1', 'SHA-256', 'SHA-384', 'SHA-512']);
  const JWK_ALG = { __proto__: null, 'SHA-1': 'HS1', 'SHA-256': 'HS256', 'SHA-384': 'HS384', 'SHA-512': 'HS512' };
  const BLOCK_BYTES = { __proto__: null, 'SHA-1': 64, 'SHA-256': 64, 'SHA-384': 128, 'SHA-512': 128 };

  function notSupported(what) {
    return new DOMException(what + ' is not supported by this runtime', 'NotSupportedError');
  }
  function algorithmName(algorithm) {
    if (typeof algorithm === 'string') return algorithm;
    if (algorithm !== null && typeof algorithm === 'object' && algorithm.name !== undefined) {
      return String(algorithm.name);
    }
    throw new TypeError('Algorithm: Not an object');
  }
  function normalizeHash(algorithm) {
    const name = algorithmName(algorithm).toUpperCase();
    return HASHES.has(name) ? name : null;
  }
  function toBytes(data, method) {
    const view = bufferSourceBytes(data);
    if (view === null) {
      throw new TypeError("Failed to execute '" + method + "' on 'SubtleCrypto': parameter is not of type 'BufferSource'.");
    }
    return view;
  }
  function toArrayBuffer(bytes) {
    return ReflectApply(abSlice, bytes.buffer, [bytes.byteOffset, bytes.byteOffset + bytes.length]);
  }
  function base64urlEncode(bytes) {
    let binary = '';
    for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
    return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }
  function base64urlDecode(text) {
    const binary = atob(String(text).replace(/-/g, '+').replace(/_/g, '/'));
    const bytes = new Uint8ArrayCtor(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return bytes;
  }
  function checkUsages(usages, allowed) {
    if (usages === null || usages === undefined || typeof usages[Symbol.iterator] !== 'function') {
      throw new TypeError('keyUsages must be a sequence');
    }
    const list = Array.from(usages, (usage) => String(usage));
    for (const usage of list) {
      if (!allowed.includes(usage)) {
        throw new DOMException('Cannot create a key using the specified key usages: ' + usage, 'SyntaxError');
      }
    }
    if (list.length === 0) {
      throw new DOMException('Usages cannot be empty', 'SyntaxError');
    }
    return list;
  }
  function cloneAlgorithm(alg) {
    const copy = { name: alg.name };
    if (alg.hash !== undefined) copy.hash = { name: alg.hash.name };
    if (alg.length !== undefined) copy.length = alg.length;
    return copy;
  }

  let keyRecord;
  let createKey;
  class CryptoKey {
    #type;
    #extractable;
    #algorithm;
    #usages;
    #bytes;
    constructor(key, init) {
      if (key !== illegal) throw new TypeError('Illegal constructor');
      this.#type = init.type;
      this.#extractable = init.extractable;
      this.#algorithm = init.algorithm;
      this.#usages = init.usages;
      this.#bytes = init.bytes;
    }
    get type() { return this.#type; }
    get extractable() { return this.#extractable; }
    get algorithm() { return cloneAlgorithm(this.#algorithm); }
    get usages() { return this.#usages.slice(); }
    [customInspect]() {
      return 'CryptoKey { type: ' + JSON.stringify(this.#type) + ', algorithm: ' + this.#algorithm.name + ' }';
    }
    static {
      keyRecord = (value) => (typeof value === 'object' && value !== null && #bytes in value
        ? {
          type: value.#type,
          extractable: value.#extractable,
          algorithm: value.#algorithm,
          usages: value.#usages,
          bytes: value.#bytes,
        }
        : null);
      createKey = (init) => new CryptoKey(illegal, init);
    }
  }
  Object.defineProperty(CryptoKey.prototype, Symbol.toStringTag, { value: 'CryptoKey', configurable: true });

  cloneHooks.push((value, memory) => {
    const record = keyRecord(value);
    if (record === null) return NOT_CLONED;
    const out = createKey({
      type: record.type,
      extractable: record.extractable,
      algorithm: cloneAlgorithm(record.algorithm),
      usages: record.usages.slice(),
      bytes: ReflectApply(taSlice, record.bytes, []),
    });
    memory.set(value, out);
    return out;
  });

  function hmacKeyFromBytes(bytes, hash, extractable, usages) {
    return createKey({
      type: 'secret', extractable: Boolean(extractable), usages: usages.slice(),
      algorithm: { name: 'HMAC', hash: { name: hash }, length: bytes.length * 8 },
      bytes: ReflectApply(taSlice, bytes, []),
    });
  }
  function requireHmacKey(key, usage, method) {
    const record = keyRecord(key);
    if (record === null || record.algorithm.name !== 'HMAC') {
      throw new TypeError("Failed to execute '" + method + "' on 'SubtleCrypto': parameter is not a valid HMAC CryptoKey.");
    }
    if (!record.usages.includes(usage)) {
      throw new DOMException('key.usages does not permit this operation', 'InvalidAccessError');
    }
    return record;
  }

  class SubtleCrypto {
    constructor(key = undefined) {
      if (key !== illegal) throw new TypeError('Illegal constructor');
    }

    digest(algorithm, data) {
      return new Promise((resolve) => {
        const hash = normalizeHash(algorithm);
        if (hash === null) throw notSupported(algorithmName(algorithm));
        resolve(toArrayBuffer(host.digest(hash, toBytes(data, 'digest'))));
      });
    }

    importKey(format, keyData, algorithm, extractable, keyUsages) {
      return new Promise((resolve) => {
        if (algorithmName(algorithm).toUpperCase() !== 'HMAC') {
          throw notSupported(algorithmName(algorithm));
        }
        const hash = normalizeHash(algorithm.hash);
        if (hash === null) throw notSupported('HMAC hash ' + String(algorithm.hash));
        const usages = checkUsages(keyUsages, ['sign', 'verify']);
        const ext = Boolean(extractable);
        let bytes;
        if (format === 'raw') {
          bytes = toBytes(keyData, 'importKey');
          if (bytes.length === 0) {
            throw new DOMException('Zero-length key is not supported', 'DataError');
          }
        } else if (format === 'jwk') {
          if (keyData === null || typeof keyData !== 'object' || keyData.kty !== 'oct' || keyData.k === undefined) {
            throw new DOMException('Invalid JWK key', 'DataError');
          }
          if (keyData.use !== undefined && String(keyData.use) !== 'sig') {
            throw new DOMException('Invalid JWK "use" Parameter', 'DataError');
          }
          if (keyData.alg !== undefined && String(keyData.alg) !== JWK_ALG[hash]) {
            throw new DOMException('JWK "alg" does not match the requested algorithm', 'DataError');
          }
          if (ext && keyData.ext === false) {
            throw new DOMException('JWK "ext" Parameter and extractable mismatch', 'DataError');
          }
          if (keyData.key_ops !== undefined) {
            if (keyData.key_ops === null || typeof keyData.key_ops !== 'object' ||
              typeof keyData.key_ops[Symbol.iterator] !== 'function') {
              throw new DOMException('Invalid JWK "key_ops" Parameter', 'DataError');
            }
            const ops = Array.from(keyData.key_ops, (op) => String(op));
            for (const usage of usages) {
              if (!ops.includes(usage)) {
                throw new DOMException('Key operations and usage mismatch', 'DataError');
              }
            }
          }
          try {
            bytes = base64urlDecode(keyData.k);
          } catch (e) {
            throw new DOMException('Invalid JWK "k" Parameter', 'DataError');
          }
          if (bytes.length === 0) {
            throw new DOMException('Zero-length key is not supported', 'DataError');
          }
        } else {
          throw notSupported("Key format '" + String(format) + "'");
        }
        resolve(hmacKeyFromBytes(bytes, hash, ext, usages));
      });
    }

    generateKey(algorithm, extractable, keyUsages) {
      return new Promise((resolve) => {
        if (algorithmName(algorithm).toUpperCase() !== 'HMAC') {
          throw notSupported(algorithmName(algorithm));
        }
        const hash = normalizeHash(algorithm.hash);
        if (hash === null) throw notSupported('HMAC hash ' + String(algorithm.hash));
        const usages = checkUsages(keyUsages, ['sign', 'verify']);
        let bits;
        if (algorithm.length === undefined) {
          bits = BLOCK_BYTES[hash] * 8;
        } else {
          const rawLength = Number(algorithm.length);
          if (!Number.isFinite(rawLength)) {
            throw new DOMException('Invalid key length', 'OperationError');
          }
          bits = Math.trunc(rawLength);
        }
        if (!(bits > 0)) throw new DOMException('Invalid key length', 'OperationError');
        const byteLength = Math.ceil(bits / 8);
        const bytes = new Uint8ArrayCtor(byteLength);
        for (let offset = 0; offset < byteLength; offset += 65536) {
          const end = offset + 65536 < byteLength ? offset + 65536 : byteLength;
          getRandomValues.call(cryptoInstance, ReflectApply(taSubarray, bytes, [offset, end]));
        }
        resolve(hmacKeyFromBytes(bytes, hash, extractable, usages));
      });
    }

    exportKey(format, key) {
      return new Promise((resolve) => {
        const record = keyRecord(key);
        if (record === null) {
          throw new TypeError("Failed to execute 'exportKey' on 'SubtleCrypto': parameter 2 is not of type 'CryptoKey'.");
        }
        if (!record.extractable) {
          throw new DOMException('key is not extractable', 'InvalidAccessError');
        }
        if (format === 'raw') {
          resolve(toArrayBuffer(record.bytes.slice()));
          return;
        }
        if (format === 'jwk') {
          resolve({
            kty: 'oct', k: base64urlEncode(record.bytes), alg: JWK_ALG[record.algorithm.hash.name],
            key_ops: record.usages.slice(), ext: record.extractable,
          });
          return;
        }
        throw notSupported("Key format '" + String(format) + "'");
      });
    }

    sign(algorithm, key, data) {
      return new Promise((resolve) => {
        if (algorithmName(algorithm).toUpperCase() !== 'HMAC') {
          throw notSupported(algorithmName(algorithm));
        }
        const record = requireHmacKey(key, 'sign', 'sign');
        resolve(toArrayBuffer(host.hmac(record.algorithm.hash.name, record.bytes, toBytes(data, 'sign'))));
      });
    }

    verify(algorithm, key, signature, data) {
      return new Promise((resolve) => {
        if (algorithmName(algorithm).toUpperCase() !== 'HMAC') {
          throw notSupported(algorithmName(algorithm));
        }
        const record = requireHmacKey(key, 'verify', 'verify');
        const expected = host.hmac(record.algorithm.hash.name, record.bytes, toBytes(data, 'verify'));
        const actual = toBytes(signature, 'verify');
        // Constant-time comparison.
        let diff = expected.length ^ actual.length;
        for (let i = 0; i < expected.length && i < actual.length; i++) diff |= expected[i] ^ actual[i];
        resolve(diff === 0);
      });
    }

    encrypt() { return Promise.reject(notSupported('encrypt')); }
    decrypt() { return Promise.reject(notSupported('decrypt')); }
    deriveBits() { return Promise.reject(notSupported('deriveBits')); }
    deriveKey() { return Promise.reject(notSupported('deriveKey')); }
    wrapKey() { return Promise.reject(notSupported('wrapKey')); }
    unwrapKey() { return Promise.reject(notSupported('unwrapKey')); }
  }
  Object.defineProperty(SubtleCrypto.prototype, Symbol.toStringTag, { value: 'SubtleCrypto', configurable: true });

  const subtle = new SubtleCrypto(illegal);
  Object.defineProperty(Crypto.prototype, 'subtle', {
    get() { return subtle; },
    enumerable: false,
    configurable: true,
  });

  define(g, 'SubtleCrypto', SubtleCrypto);
  define(g, 'CryptoKey', CryptoKey);
})
''';
