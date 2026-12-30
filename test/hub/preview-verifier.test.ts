import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import {
  createChromePreviewVerifier,
  findChromeBinary,
} from '../../src/adapters/preview/verifier.ts'

test(
  'ChromePreviewVerifier captures screenshot and interacts with a local HTTP server',
  { timeout: 30_000 },
  async (t) => {
    if (!(await findChromeBinary())) {
      t.skip('No Chrome/Chromium binary available in this environment')
      return
    }

    const srv = createServer((_req, res) => {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' })
      res.end(
        '<!doctype html><html><head><title>Preview Verifier</title></head><body><h1>Ready</h1><button id="go" onclick="document.title=\'Clicked\'">Go</button></body></html>',
      )
    })
    await new Promise<void>((resolve) => srv.listen(0, '127.0.0.1', () => resolve()))
    const addr = srv.address()
    const port = typeof addr === 'object' && addr ? addr.port : 0
    const url = `http://127.0.0.1:${port}`
    const verifier = createChromePreviewVerifier()

    try {
      const shot = await verifier.screenshot({ url, viewportWidth: 800, viewportHeight: 600 })
      assert.equal(shot.ok, true, `screenshot failed: ${shot.error ?? shot.summary}`)
      assert.equal(shot.title, 'Preview Verifier')
      assert.equal(shot.consoleErrorCount, 0)
      assert.ok((shot.screenshotBase64?.length ?? 0) > 100)

      const clicked = await verifier.interact({ url, action: 'click', selector: '#go' })
      assert.equal(clicked.ok, true, `click failed: ${clicked.error ?? ''}`)
    } finally {
      srv.closeAllConnections()
      await new Promise<void>((resolve) => srv.close(() => resolve()))
    }
  },
)
