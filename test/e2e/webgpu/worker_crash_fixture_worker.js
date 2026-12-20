import '../../../build/web_sampler_controls/bridge/llama_webgpu_bridge_worker.js';

let interruptedCall;
self.addEventListener('message', ({ data }) => {
  if (data.method === 'createCompletion' &&
      data.args[0] === 'Simulate a completion worker crash:') {
    interruptedCall = data.id;
  }
}, true);

const send = self.postMessage.bind(self);
let crashed = false;

// Suppress the final result so the uncaught error reaches the pending call.
self.postMessage = (message, ...args) => {
  const isInterruptedCall = message.id !== undefined && message.id === interruptedCall;
  if (isInterruptedCall && crashed) return;
  send(message, ...args);
  if (isInterruptedCall && message.type === 'event' && message.event === 'token') {
    crashed = true;
    setTimeout(() => {
      throw new Error('Worker failed after delivering a token');
    }, 0);
  }
};
