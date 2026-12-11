import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_webview_tauri/flutter_webview_tauri.dart';

void main() {
  runApp(const ExampleApp());
}

const String _demoHtml = r'''
<!doctype html>
<html>
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>flutter_webview_tauri bridge</title>
    <style>
      :root { color-scheme: light dark; }
      body {
        margin: 0;
        padding: 24px;
        font-family: system-ui, sans-serif;
        background: #10131a;
        color: #e8edf7;
      }
      h1 { font-size: 22px; }
      p { line-height: 1.5; color: #aab6cc; }
      button {
        border: 0;
        border-radius: 10px;
        padding: 12px 16px;
        background: #4f8cff;
        color: white;
        font-weight: 600;
      }
      #host { margin-top: 20px; padding: 12px; border-radius: 10px; background: #1b2230; }
    </style>
  </head>
  <body>
    <h1>Local HTML + Dart bridge</h1>
    <p>This document is loaded with <code>loadHtmlString</code>. It keeps the
    same JavaScript API on Android, Linux, Windows and Web.</p>
    <button id="send">Send a message to Dart</button>
    <p id="host">Waiting for a message from the host...</p>
    <script>
      function send() {
        window.tauriWebView.postMessage('demo', 'Hello from the page');
      }
      function attach() {
        if (!window.tauriWebView) {
          setTimeout(attach, 50);
          return;
        }
        document.getElementById('send').addEventListener('click', send);
        window.tauriWebView.onMessage(function (channel, message) {
          document.getElementById('host').textContent = channel + ': ' + message;
        });
      }
      attach();
    </script>
  </body>
</html>
''';

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'flutter_webview_tauri',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF4F8CFF),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const String _startUrl = 'https://example.com';

  final TextEditingController _urlController =
      TextEditingController(text: _startUrl);
  final List<String> _events = <String>[];
  TauriWebViewController? _controller;
  String _loadedUrl = _startUrl;
  bool _paused = false;
  bool _showLog = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _printMemory());
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  void _log(String message) {
    if (!mounted) {
      return;
    }
    setState(() {
      _events.insert(0, '${DateTime.now().toIso8601String().substring(11, 19)}  $message');
      if (_events.length > 40) {
        _events.removeLast();
      }
    });
  }

  Future<void> _printMemory() async {
    final info = await TauriWebView.memoryInfo();
    _log(info.toString());
  }

  Future<void> _go() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      return;
    }
    setState(() => _loadedUrl = url);
    _log('loadUrl($url)');
    await _controller?.loadUrl(url);
  }

  Future<void> _loadHtml() async {
    _log('loadHtmlString(demo)');
    await _controller?.loadHtmlString(_demoHtml, baseUrl: 'https://example.com/');
  }

  Future<void> _evaluate() async {
    final result = await _controller?.runJavaScript('document.title');
    _log('document.title = $result');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('flutter_webview_tauri'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Trim memory',
            onPressed: () async {
              await _controller?.trimMemory();
              await _printMemory();
            },
            icon: const Icon(Icons.savings_outlined),
          ),
          IconButton(
            tooltip: 'Show/hide log',
            onPressed: () => setState(() => _showLog = !_showLog),
            icon: Icon(_showLog ? Icons.terminal : Icons.terminal_outlined),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: <Widget>[
                IconButton(
                  tooltip: 'Back',
                  onPressed: () => _controller?.goBack(),
                  icon: const Icon(Icons.arrow_back),
                ),
                IconButton(
                  tooltip: 'Forward',
                  onPressed: () => _controller?.goForward(),
                  icon: const Icon(Icons.arrow_forward),
                ),
                IconButton(
                  tooltip: 'Reload',
                  onPressed: () => _controller?.reload(),
                  icon: const Icon(Icons.refresh),
                ),
                Expanded(
                  child: TextField(
                    controller: _urlController,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      hintText: 'https://example.com',
                    ),
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _go(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _go, child: const Text('Go')),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                FilterChip(
                  label: const Text('Pause rendering'),
                  selected: _paused,
                  onSelected: (bool value) {
                    setState(() => _paused = value);
                    _log('setPaused($value)');
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.code, size: 18),
                  label: const Text('HTML demo'),
                  onPressed: _loadHtml,
                ),
                ActionChip(
                  avatar: const Icon(Icons.call_made, size: 18),
                  label: const Text('Host → page'),
                  onPressed: () {
                    _log('postMessage(host)');
                    _controller?.postMessage('host', 'Hello from Dart');
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.memory, size: 18),
                  label: const Text('Evaluate JS'),
                  onPressed: _evaluate,
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: ColoredBox(
              color: Colors.black12,
              child: TauriWebView(
                initialUrl: _loadedUrl,
                paused: _paused,
                settings: const TauriWebViewSettings(
                  memoryMode: TauriWebViewMemoryMode.low,
                  debuggingEnabled: true,
                  backgroundColor: 0xFF10131A,
                ),
                onWebViewCreated: (controller) {
                  _controller = controller;
                  _log('WebView created (#${controller.viewId})');
                },
                onPageStarted: (url) => _log('pageStarted $url'),
                onPageFinished: (url) => _log('pageFinished $url'),
                onTitleChanged: (title) => _log('title $title'),
                onProgress: (progress) => _log('progress $progress%'),
                onConsoleMessage: (message) => _log('console $message'),
                onError: (error) => _log('error $error'),
                onRenderProcessGone: (reason) => _log('renderer gone $reason'),
                onMessage: (channel, message) =>
                    _log('message [$channel] $message'),
                onNavigationRequest: (url) {
                  final allowed = url.startsWith('http://') ||
                      url.startsWith('https://') ||
                      url.startsWith('about:') ||
                      url.startsWith('data:');
                  _log('navigation ${allowed ? 'allowed' : 'blocked'} $url');
                  return allowed;
                },
              ),
            ),
          ),
          if (_showLog)
            SizedBox(
              height: 150,
              child: DecoratedBox(
                decoration: const BoxDecoration(color: Color(0xFF10131A)),
                child: ListView.builder(
                  padding: const EdgeInsets.all(8),
                  itemCount: _events.length,
                  itemBuilder: (context, index) {
                    return Text(
                      _events[index],
                      style: const TextStyle(
                        color: Color(0xFF9FB0CC),
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}
