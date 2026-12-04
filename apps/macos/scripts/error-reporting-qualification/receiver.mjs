// Loopback stand-in for the Convex error-reporting receiver: records every request verbatim.
// node receiver.mjs <port> <requests.jsonl>. POST /control/capture with accept, hold or retry.
// Each capture is also logged when its headers arrive, so a capture abandoned mid-body counts.
// A request closed before its body ends logs its headers and the bytes that arrived.
// A held capture logs when the app closes it, with how long it was held.
import { appendFileSync } from 'node:fs';
import { createServer } from 'node:http';

const [port, log] = process.argv.slice(2);
let capture = 'accept';
const replies = {
  enable: { status: 'enabled' },
  revoke: { status: 'disabled' },
  delete: { status: 'complete' },
  status: { status: 'complete' },
};
const captureReplies = {
  accept: { status: 'accepted' },
  retry: { status: 'retry', retryAfterMs: 3_600_000 },
};
createServer((request, response) => {
  if (request.url === '/api/error-reporting/capture') {
    appendFileSync(log, `${JSON.stringify({ arrived: request.url })}\n`);
  }
  let body = '';
  request.on('data', (chunk) => {
    body += chunk;
  });
  request.on('close', () => {
    if (!request.complete) {
      const { url, headers } = request;
      appendFileSync(
        log,
        `${JSON.stringify({ interrupted: url, headers, partial: body })}\n`,
      );
    }
  });
  request.on('end', () => {
    if (request.url === '/control/capture') {
      capture = body;
      response.end();
      return;
    }
    const { method, url, headers } = request;
    const at = new Date().toISOString();
    appendFileSync(
      log,
      `${JSON.stringify({ at, method, url, headers, body, capture })}\n`,
    );
    const operation = url.replace('/api/error-reporting/', '');
    if (operation === 'capture' && capture === 'hold') {
      const started = Date.now();
      response.on('close', () => {
        const heldMs = Date.now() - started;
        appendFileSync(log, `${JSON.stringify({ closed: url, heldMs })}\n`);
      });
      return;
    }
    const reply =
      operation === 'capture' ? captureReplies[capture] : replies[operation];
    response.writeHead(reply ? 200 : 404, {
      'content-type': 'application/json',
    });
    response.end(JSON.stringify(reply ?? {}));
  });
}).listen(Number(port), '127.0.0.1');
