import fs from 'fs'
import os from 'os'
import path from 'path'
import http from 'http'
import type { AddressInfo } from 'net'
import express from 'express'

jest.mock('../middleware/auth.js', () => {
  const pass = (_req: unknown, _res: unknown, next: () => void) => next()
  return { authenticateToken: pass, authenticateTokenFlexible: pass }
})
jest.mock('../modules/task/taskManager.js', () => ({ taskManager: {} }))
jest.mock('../modules/task/compressionWorker.js', () => ({ compressionWorker: {} }))
jest.mock('../modules/task/fileOperationWorker.js', () => ({ executeFileOperation: jest.fn() }))
jest.mock('../modules/chunkUploadManager.js', () => ({ ChunkUploadManager: jest.fn() }))
jest.mock('../utils/zipToolsManager.js', () => ({ zipToolsManager: {} }))
jest.mock('../utils/logger.js', () => ({
  __esModule: true,
  default: { info: jest.fn(), warn: jest.fn(), error: jest.fn(), debug: jest.fn() }
}))

import filesRouter from '../routes/files.js'

// 以普通用户运行时，chmod 000 的文件 stat 成功但 open 失败（EACCES），
// 即 createReadStream 在 stat 之后触发 'error'。root 不受权限限制，无法复现。
const canReproduce = process.platform !== 'win32' && process.getuid?.() !== 0

function get(port: number, url: string): Promise<{ status: number; body: string }> {
  return new Promise((resolve, reject) => {
    http
      .get({ port, path: url }, res => {
        let body = ''
        res.on('data', c => (body += c))
        res.on('end', () => resolve({ status: res.statusCode ?? 0, body }))
      })
      .on('error', reject)
  })
}

;(canReproduce ? describe : describe.skip)('files 路由：读取流出错', () => {
  let server: http.Server
  let port: number
  let dir: string
  let unreadable: string
  const uncaught: Error[] = []
  const onUncaught = (e: Error) => uncaught.push(e)

  beforeAll(async () => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gsm-files-'))
    unreadable = path.join(dir, 'secret.txt')
    fs.writeFileSync(unreadable, 'hello')
    fs.chmodSync(unreadable, 0o000)
    const app = express()
    app.use('/api/files', filesRouter)
    server = http.createServer(app)
    await new Promise<void>(r => server.listen(0, '127.0.0.1', r))
    port = (server.address() as AddressInfo).port
    process.on('uncaughtException', onUncaught)
  })

  afterAll(async () => {
    process.off('uncaughtException', onUncaught)
    server.closeAllConnections()
    await new Promise(r => server.close(r))
    fs.chmodSync(unreadable, 0o600)
    fs.rmSync(dir, { recursive: true, force: true })
  })

  it.each(['/api/files/read', '/api/files/download'])(
    '%s 在流出错时返回 500 且不产生未捕获异常',
    async route => {
      uncaught.length = 0
      const res = await Promise.race([
        get(port, `${route}?path=${encodeURIComponent(unreadable)}`),
        new Promise<never>((_, rej) => setTimeout(() => rej(new Error('请求未响应')), 3000))
      ]).catch(e => ({ status: 0, body: String(e) }))
      expect(uncaught).toEqual([])
      expect(res.status).toBe(500)
    }
  )
})
