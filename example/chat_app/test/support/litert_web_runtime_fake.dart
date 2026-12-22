String liteRtWebFakeOutput = 'ok';
bool liteRtWebFakeReadsThinking = false;
final liteRtWebFakeThinkingRequests = <bool?>[];

void installLiteRtWebRuntimeFake() {
  throw UnsupportedError('This fixture runs only in browser tests.');
}

void restoreLiteRtWebRuntime() {}
