part of '../web_apis.dart';

/// One HTTP exchange requested by JS `fetch`.
///
/// A [JsFetchHandler] must perform exactly this request and **must not follow
/// redirects**: redirect policy, the URL allow-list and the redirect limit are
/// applied by the runtime between hops so that every hop is checked.
final class JsFetchRequest {
  const JsFetchRequest({
    required this.url,
    required this.method,
    required this.headers,
    required this.body,
    required this.onAbort,
  });

  final Uri url;
  final String method;
  final List<MapEntry<String, String>> headers;

  /// Request body, already fully buffered, or `null`.
  final Uint8List? body;

  /// Completes when JS aborts the request or the engine is reset.
  final Future<void> onAbort;
}

/// Result of a [JsFetchHandler] call.
final class JsFetchResponse {
  const JsFetchResponse({
    required this.status,
    required this.body,
    this.statusText = '',
    this.headers = const [],
  });

  final int status;
  final String statusText;
  final List<MapEntry<String, String>> headers;

  /// Response body. Back-pressure follows JS reads: the runtime pauses this
  /// subscription until the script asks for the next chunk.
  final Stream<List<int>> body;
}

/// Performs a single HTTP exchange for JS `fetch`.
typedef JsFetchHandler =
    Future<JsFetchResponse> Function(JsFetchRequest request);

/// Network access for JS `fetch`. Passing this to [JsWebApis] enables the
/// global `fetch` and installs the modules it requires. This object, not the
/// module set, is the network policy: see [allowUrl].
final class JsFetchOptions {
  const JsFetchOptions({
    this.allowUrl,
    this.handler,
    this.maxResponseBytes = kDefaultJsMemoryLimit,
    this.maxRedirects = 20,
    this.connectionTimeout,
  }) : _allowUrlAsync = null;

  const JsFetchOptions._isolate({
    Future<bool> Function(Uri url)? allowUrlAsync,
    this.maxResponseBytes = kDefaultJsMemoryLimit,
    this.maxRedirects = 20,
    this.connectionTimeout,
  }) : allowUrl = null,
       handler = null,
       _allowUrlAsync = allowUrlAsync;

  /// Called for the request URL and for every redirect hop. Returning false
  /// fails the fetch with a `TypeError`. `null` allows every `http:`/`https:`
  /// URL, which is rarely what untrusted scripts should get.
  final bool Function(Uri url)? allowUrl;

  /// Package-internal async URL checker used when `JsIsolateRuntime` bridges
  /// [allowUrl] back to the host isolate.
  final Future<bool> Function(Uri url)? _allowUrlAsync;

  /// Network implementation. `null` uses a [HttpClient] owned by the runtime
  /// and closed when the engine is disposed or reset.
  final JsFetchHandler? handler;

  /// Maximum response body bytes; the body stream errors past it. 0 = unlimited.
  final int maxResponseBytes;

  final int maxRedirects;
  final Duration? connectionTimeout;
}

/// Default [JsFetchHandler]: one `dart:io` [HttpClient] request, no redirects.
class _HttpClientFetchHandler {
  _HttpClientFetchHandler(this._options, this._userAgent);

  final JsFetchOptions _options;
  final String _userAgent;
  HttpClient? _client;

  static const _skippedRequestHeaders = {
    'content-length',
    'host',
    'transfer-encoding',
  };

  HttpClient get _http {
    final existing = _client;
    if (existing != null) return existing;
    final client = HttpClient()
      ..connectionTimeout = _options.connectionTimeout
      ..userAgent = _userAgent;
    _client = client;
    return client;
  }

  Future<JsFetchResponse> call(JsFetchRequest request) async {
    var aborted = false;
    var headersReceived = false;
    HttpClientRequest? activeRequest;
    unawaited(
      request.onAbort.then((_) {
        aborted = true;
        if (headersReceived) return;
        final req = activeRequest;
        activeRequest = null;
        if (req != null) {
          try {
            req.abort();
          } catch (_) {}
        }
      }),
    );
    if (aborted) {
      throw const _FetchFailure('request aborted');
    }
    final httpRequest = await _http.openUrl(request.method, request.url);
    if (aborted) {
      try {
        httpRequest.abort();
      } catch (_) {}
      throw const _FetchFailure('request aborted');
    }
    activeRequest = httpRequest;
    final HttpClientResponse response;
    try {
      httpRequest.followRedirects = false;
      final seenHeaders = <String>{};
      for (final header in request.headers) {
        final lower = header.key.toLowerCase();
        if (_skippedRequestHeaders.contains(lower)) continue;
        try {
          if (seenHeaders.add(lower)) {
            httpRequest.headers.set(
              header.key,
              header.value,
              preserveHeaderCase: true,
            );
          } else {
            httpRequest.headers.add(
              header.key,
              header.value,
              preserveHeaderCase: true,
            );
          }
        } on FormatException catch (e) {
          throw _FetchFailure('invalid request header: ${e.message}');
        }
      }
      final body = request.body;
      if (body != null) {
        httpRequest.contentLength = body.length;
        httpRequest.add(body);
      } else if (request.method == 'POST' ||
          request.method == 'PUT' ||
          request.method == 'PATCH') {
        httpRequest.contentLength = 0;
      }
      response = await httpRequest.close();
      headersReceived = true;
    } catch (_) {
      if (!headersReceived) {
        try {
          httpRequest.abort();
        } catch (_) {}
      }
      rethrow;
    } finally {
      activeRequest = null;
    }
    if (aborted) {
      await _FetchHost._discardBody(response);
      throw const _FetchFailure('request aborted');
    }
    final decompressed =
        response.compressionState ==
        HttpClientResponseCompressionState.decompressed;
    final headers = <MapEntry<String, String>>[];
    response.headers.forEach((name, values) {
      if (decompressed) {
        final lower = name.toLowerCase();
        if (lower == 'content-encoding' || lower == 'content-length') return;
      }
      for (final value in values) {
        headers.add(MapEntry(name, value));
      }
    });
    return JsFetchResponse(
      status: response.statusCode,
      statusText: response.reasonPhrase,
      headers: headers,
      body: response,
    );
  }

  void close() {
    _client?.close(force: true);
    _client = null;
  }
}

class _FetchOperation {
  _FetchOperation(
    this.id,
    this.url,
    this.method,
    this.headers,
    this.body,
    this.redirect,
  );

  final int id;
  Uri url;
  String method;
  List<MapEntry<String, String>> headers;
  Uint8List? body;
  final String redirect;
  bool aborted = false;
  Completer<void>? currentAbort;
  StreamSubscription<List<int>>? subscription;
  bool redirected = false;
  bool inOnData = false;
  int received = 0;

  void triggerAbort() {
    aborted = true;
    final hopAbort = currentAbort;
    currentAbort = null;
    if (hopAbort != null && !hopAbort.isCompleted) {
      hopAbort.complete();
    }
  }

  void cancelSubscription() {
    final fut = subscription?.cancel();
    subscription = null;
    if (fut != null) {
      unawaited(fut.catchError((_) {}));
    }
  }
}

/// Dart side of the JS `fetch` implementation.
class _FetchHost {
  _FetchHost(this._web, this._options, String userAgent)
    : _ownedHandler = _options.handler == null
          ? _HttpClientFetchHandler(_options, userAgent)
          : null;

  final WebApiHost _web;
  final JsFetchOptions _options;
  final _HttpClientFetchHandler? _ownedHandler;
  final Map<int, _FetchOperation> _operations = {};
  Map<String, JsInvokable> _exports = const {};
  bool _disposed = false;

  static const _redirectStatuses = {301, 302, 303, 307, 308};
  static const _bodyHeaders = {
    'content-encoding',
    'content-language',
    'content-location',
    'content-type',
  };
  static const _sensitiveRedirectHeaders = {
    'authorization',
    'proxy-authorization',
    'cookie',
  };
  static const _forbiddenMethods = {'CONNECT', 'TRACE', 'TRACK'};
  static const _validRedirectModes = {'follow', 'error', 'manual'};
  static final RegExp _httpTokenPattern = RegExp(
    r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$",
  );
  static final RegExp _digitsPattern = RegExp(r'^[0-9]+$');
  static final RegExp _octalPattern = RegExp(r'^[0-7]+$');
  static final RegExp _hexPattern = RegExp(r'^[0-9A-Fa-f]+$');

  static Future<void> _discardBody(Stream<List<int>> body) async {
    try {
      final sub = body.listen(null, onError: (_) {});
      await sub.cancel();
    } catch (_) {}
  }

  static String _describeFetchError(Object error) {
    if (error is _FetchFailure) return error.message;
    if (error is TimeoutException) return 'connection timed out';
    if (error is HandshakeException || error is TlsException) {
      return 'TLS handshake failed';
    }
    if (error is SocketException) return 'connection failed';
    if (error is HttpException) return 'HTTP protocol error';
    if (error is FormatException) return 'invalid URL';
    if (error is IOException) return 'network I/O error';
    return 'request failed';
  }

  static int? _parseIPv4Number(String input) {
    if (input.isEmpty) return null;
    var radix = 10;
    var text = input;
    if (text.length >= 2 && (text.startsWith('0x') || text.startsWith('0X'))) {
      text = text.substring(2);
      radix = 16;
    } else if (text.length >= 2 && text.startsWith('0')) {
      text = text.substring(1);
      radix = 8;
    }
    if (text.isEmpty) return 0;
    final pattern = radix == 10
        ? _digitsPattern
        : radix == 16
        ? _hexPattern
        : _octalPattern;
    if (!pattern.hasMatch(text)) return null;
    final parsed = int.tryParse(text, radix: radix);
    if (parsed == null || parsed < 0 || parsed > 0xffffffff) return null;
    return parsed;
  }

  static bool _endsInNumber(String host) {
    final parts = host.split('.');
    if (parts.length > 1 && parts.last.isEmpty) parts.removeLast();
    if (parts.isEmpty) return false;
    final last = parts.last;
    if (last.isEmpty) return false;
    if (_digitsPattern.hasMatch(last)) return true;
    if (last.length >= 2 &&
        (last.startsWith('0x') || last.startsWith('0X')) &&
        (last.length == 2 || _hexPattern.hasMatch(last.substring(2)))) {
      return true;
    }
    return false;
  }

  static int? _parseIPv4(String host) {
    final parts = host.split('.');
    if (parts.length > 1 && parts.last.isEmpty) parts.removeLast();
    if (parts.isEmpty || parts.length > 4) return null;
    final numbers = <int>[];
    for (final part in parts) {
      final value = _parseIPv4Number(part);
      if (value == null) return null;
      numbers.add(value);
    }
    for (var i = 0; i < numbers.length - 1; i++) {
      if (numbers[i] > 255) return null;
    }
    final limit = 1 << (8 * (5 - numbers.length));
    if (numbers.last >= limit) return null;
    var address = numbers.removeLast();
    for (var i = 0; i < numbers.length; i++) {
      address += numbers[i] * (1 << (8 * (3 - i)));
    }
    return address;
  }

  static String _serializeIPv4(int address) =>
      '${(address >> 24) & 0xff}.${(address >> 16) & 0xff}.'
      '${(address >> 8) & 0xff}.${address & 0xff}';

  static Uri _normalizeFetchUrl(Uri uri, {required String invalidMessage}) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw _FetchFailure('unsupported scheme: $scheme');
    }
    final host = uri.host;
    if (host.isEmpty || host.startsWith('.') || host.contains('..')) {
      throw _FetchFailure(invalidMessage);
    }
    if (!host.contains(':') && _endsInNumber(host)) {
      final ipv4 = _parseIPv4(host);
      if (ipv4 == null) throw _FetchFailure(invalidMessage);
      final canonical = _serializeIPv4(ipv4);
      if (canonical != host) return uri.replace(host: canonical);
    }
    return uri;
  }

  static bool _isSameHttpOrigin(Uri a, Uri b) {
    if ((a.scheme != 'http' && a.scheme != 'https') ||
        (b.scheme != 'http' && b.scheme != 'https')) {
      return false;
    }
    if (a.host.isEmpty || b.host.isEmpty) return false;
    int effectivePort(Uri u) =>
        u.hasPort ? u.port : (u.scheme == 'https' ? 443 : 80);
    return a.scheme == b.scheme &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        effectivePort(a) == effectivePort(b);
  }

  Map<String, Function> hostFunctions() => {
    'start': _start,
    'pull': _pull,
    'cancel': _cancel,
    'abort': _abortRequest,
  };

  void bind(Map<String, JsInvokable> exports) {
    _exports = exports;
  }

  JsFetchHandler get _handler => _options.handler ?? _ownedHandler!.call;

  void _start(
    int id,
    String url,
    String method,
    List<dynamic> headers,
    dynamic body,
    String redirect,
  ) {
    if (_disposed) return;
    final parsed = Uri.tryParse(url);
    if (parsed == null) {
      _fail(id, 'invalid URL');
      return;
    }
    if (!_httpTokenPattern.hasMatch(method) ||
        _forbiddenMethods.contains(method.toUpperCase())) {
      _fail(id, 'forbidden or invalid HTTP method');
      return;
    }
    if (!_validRedirectModes.contains(redirect)) {
      _fail(id, 'invalid redirect mode');
      return;
    }
    final operation = _FetchOperation(
      id,
      parsed,
      method,
      [
        for (final header in headers)
          MapEntry('${(header as List)[0]}', '${header[1]}'),
      ],
      body is Uint8List
          ? body
          : body is List<int>
          ? Uint8List.fromList(body)
          : null,
      redirect,
    );
    _operations[id] = operation;
    unawaited(_run(operation));
  }

  Future<void> _run(_FetchOperation operation) async {
    try {
      var redirects = 0;
      while (true) {
        operation.url = _normalizeFetchUrl(
          operation.url,
          invalidMessage: 'invalid URL',
        );
        final allowAsync = _options._allowUrlAsync;
        final allow = _options.allowUrl;
        final bool allowed;
        if (allowAsync != null) {
          allowed = await allowAsync(operation.url);
          if (_disposed ||
              operation.aborted ||
              !_operations.containsKey(operation.id)) {
            return;
          }
        } else if (allow != null) {
          allowed = allow(operation.url);
        } else {
          allowed = true;
        }
        if (!allowed) {
          throw _FetchFailure(
            '${operation.url} is not allowed by the host policy',
          );
        }
        if (_disposed ||
            operation.aborted ||
            !_operations.containsKey(operation.id)) {
          return;
        }
        final hopAbort = Completer<void>();
        operation.currentAbort = hopAbort;
        final response = await _handler(
          JsFetchRequest(
            url: operation.url,
            method: operation.method,
            headers: operation.headers,
            body: operation.body,
            onAbort: hopAbort.future,
          ),
        );
        if (_disposed ||
            operation.aborted ||
            !_operations.containsKey(operation.id)) {
          operation.currentAbort = null;
          await _discardBody(response.body);
          return;
        }
        final location = _headerValue(response.headers, 'location');
        final isRedirect =
            _redirectStatuses.contains(response.status) && location != null;
        if (isRedirect && operation.redirect == 'error') {
          operation.currentAbort = null;
          await _discardBody(response.body);
          throw const _FetchFailure('redirect received with redirect: error');
        }
        if (isRedirect && operation.redirect == 'follow') {
          operation.currentAbort = null;
          await _discardBody(response.body);
          if (_disposed ||
              operation.aborted ||
              !_operations.containsKey(operation.id)) {
            return;
          }
          if (++redirects > _options.maxRedirects) {
            throw const _FetchFailure('too many redirects');
          }
          _applyRedirect(operation, response.status, location);
          continue;
        }
        _deliverResponse(operation, response);
        return;
      }
    } catch (error) {
      if (_disposed || operation.aborted) return;
      _fail(operation.id, _describeFetchError(error));
    }
  }

  void _applyRedirect(_FetchOperation operation, int status, String location) {
    final parsedLocation = Uri.tryParse(location.trim());
    if (parsedLocation == null) {
      throw const _FetchFailure('invalid redirect URL');
    }
    final resolved = operation.url.resolveUri(parsedLocation);
    final target = _normalizeFetchUrl(
      resolved,
      invalidMessage: 'invalid redirect URL',
    );
    // 303 (except GET/HEAD), and 301/302 on POST, become a bodyless GET (fetch spec).
    if ((status == 303 &&
            operation.method != 'GET' &&
            operation.method != 'HEAD') ||
        ((status == 301 || status == 302) && operation.method == 'POST')) {
      operation.method = 'GET';
      operation.body = null;
      operation.headers = operation.headers
          .where((header) => !_bodyHeaders.contains(header.key.toLowerCase()))
          .toList();
    }
    if (!_isSameHttpOrigin(target, operation.url)) {
      operation.headers = operation.headers
          .where(
            (header) =>
                !_sensitiveRedirectHeaders.contains(header.key.toLowerCase()),
          )
          .toList();
    }
    operation.url = target;
    operation.redirected = true;
  }

  static String? _headerValue(
    List<MapEntry<String, String>> headers,
    String name,
  ) {
    for (final header in headers) {
      if (header.key.toLowerCase() == name) return header.value;
    }
    return null;
  }

  void _deliverResponse(_FetchOperation operation, JsFetchResponse response) {
    // Release upload payload bytes as soon as the final response arrives so an
    // unconsumed response body never pins the request buffer in memory.
    operation.body = null;
    operation.subscription = response.body.listen(
      (chunk) {
        final active = _operations[operation.id];
        if (active == null) return;
        active.subscription?.pause();
        active.received += chunk.length;
        final limit = _options.maxResponseBytes;
        if (limit > 0 && active.received > limit) {
          _fail(
            operation.id,
            'response body exceeds maxResponseBytes ($limit)',
          );
          return;
        }
        active.inOnData = true;
        try {
          if (!_web._runTask(_exports['onChunk'], [
            operation.id,
            chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
          ])) {
            _cancel(operation.id);
          }
        } finally {
          active.inOnData = false;
        }
      },
      onDone: () {
        final removed = _operations.remove(operation.id);
        if (removed == null) return;
        removed.currentAbort = null;
        _web._runTask(_exports['onEnd'], [operation.id]);
      },
      onError: (Object error) =>
          _fail(operation.id, _describeFetchError(error)),
      cancelOnError: true,
    )..pause();
    if (!_web._runTask(_exports['onResponse'], [
      operation.id,
      response.status,
      response.statusText,
      [
        for (final header in response.headers) [header.key, header.value],
      ],
      operation.url.toString(),
      operation.redirected,
    ])) {
      _cancel(operation.id);
    }
  }

  void _pull(int id) {
    final active = _operations[id];
    if (active == null) return;
    if (active.inOnData) {
      scheduleMicrotask(() {
        if (!_disposed) _operations[id]?.subscription?.resume();
      });
    } else {
      active.subscription?.resume();
    }
  }

  void _cancel(int id) {
    final operation = _operations.remove(id);
    if (operation == null) return;
    operation.currentAbort = null;
    operation.cancelSubscription();
  }

  void _abortRequest(int id) {
    final operation = _operations.remove(id);
    if (operation == null) return;
    operation.triggerAbort();
    operation.cancelSubscription();
  }

  void _fail(int id, String message) {
    final operation = _operations.remove(id);
    if (operation != null) {
      operation.currentAbort = null;
      operation.cancelSubscription();
    }
    _web._runTask(_exports['onError'], [id, message]);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final operation in _operations.values.toList()) {
      operation.triggerAbort();
      operation.cancelSubscription();
    }
    _operations.clear();
    _ownedHandler?.close();
    _exports = const {};
  }
}

class _FetchFailure implements Exception {
  const _FetchFailure(this.message);
  final String message;
  @override
  String toString() => message;
}
