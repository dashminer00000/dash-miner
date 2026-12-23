import http from 'node:http'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const HOST = '127.0.0.1'
const PORT = Number(process.env.DASH_SITE_PORT || 18791)
const root = path.dirname(fileURLToPath(import.meta.url))
const publicDir = path.join(root, 'public')
const walletPath = path.join(root, 'data', 'wallet.json')
const devicesPath = path.join(root, 'data', 'devices.json')
const historyPath = path.join(root, 'data', 'history.json')
const statusPath = path.resolve(root, '..', 'build', 'status.txt')
const LOCAL_ONLINE_MS = 90000
const REMOTE_ONLINE_MS = 90000
const MAX_DEVICES = 64
const MAX_SAMPLES = 1500
const DAY_MS = 24 * 60 * 60 * 1000

const types = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
}

let walletCache = { at: 0, body: null, error: '' }

function readJson(file, fallback) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'))
  } catch {
    return fallback
  }
}

function writeJson(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true })
  const tmp = file + '.tmp'
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2))
  fs.renameSync(tmp, file)
}

function cleanText(value, max) {
  return String(value || '')
    .replace(/[^\w.\- ]+/g, '')
    .trim()
    .slice(0, max)
}

function cleanCoin(value) {
  const coin = String(value || '')
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, '')
    .slice(0, 8)
  return coin || 'XNA'
}

function configuredFeeBps(wallet) {
  if (wallet && Object.prototype.hasOwnProperty.call(wallet, 'feeBps')) {
    const fee = Number(wallet.feeBps)
    if (Number.isFinite(fee) && fee >= 0 && fee <= 10000) return Math.round(fee)
  }
  const pub = Number(wallet && wallet.publicFeeBps)
  if (Number.isFinite(pub) && pub >= 0 && pub <= 10000) return Math.round(pub)
  return 25
}

function localName(wallet) {
  const worker = wallet && typeof wallet.worker === 'string' ? wallet.worker : ''
  if (/^[A-Za-z0-9_-]{1,64}$/.test(worker)) return worker
  return 'dash'
}

function loadDevices() {
  const parsed = readJson(devicesPath, { devices: [] })
  const devices = Array.isArray(parsed.devices) ? parsed.devices : []
  return devices.slice(0, MAX_DEVICES)
}

function loadHistory() {
  const parsed = readJson(historyPath, { samples: [] })
  const samples = Array.isArray(parsed.samples) ? parsed.samples : []
  return samples.slice(-MAX_SAMPLES)
}

function noteMinute(text, now) {
  const minute = /minute\s+(\d+)/.exec(text)
  const rate = /rate\s+([0-9]+(?:\.[0-9]+)?)/.exec(text)
  const kernel = /kernel\s+([0-9]+(?:\.[0-9]+)?)/.exec(text)
  if (!minute || !rate || !kernel) return
  const index = Number(minute[1])
  const temp = /temp\s+([0-9]+|n\/a)/i.exec(text)
  const samples = loadHistory()
  const last = samples[samples.length - 1]
  if (last && last.minute === index && now - Number(last.t) < 120000) return
  samples.push({
    t: now,
    minute: index,
    rate: Number(rate[1]),
    kernel: Number(kernel[1]),
    temp: temp && temp[1].toLowerCase() !== 'n/a' ? Number(temp[1]) : null,
  })
  writeJson(historyPath, { samples: samples.slice(-MAX_SAMPLES) })
}

function rateSeries(samples, now) {
  const buckets = new Map()
  for (const sample of samples) {
    const t = Number(sample.t)
    const rate = Number(sample.rate)
    if (!Number.isFinite(t) || t < now - DAY_MS || !Number.isFinite(rate)) continue
    const bucket = Math.floor(t / 300000) * 300000
    const row = buckets.get(bucket) || { t: bucket, rate: 0, n: 0 }
    row.rate += rate
    row.n += 1
    buckets.set(bucket, row)
  }
  const points = [...buckets.values()]
    .sort((a, b) => a.t - b.t)
    .map((row) => ({ t: row.t, rate: Math.round((row.rate / row.n) * 100) / 100 }))
  return { available: points.length >= 2, points }
}

function finishedHours(samples, now) {
  const hours = new Map()
  for (const sample of samples) {
    const t = Number(sample.t)
    const rate = Number(sample.rate)
    const kernel = Number(sample.kernel)
    if (!Number.isFinite(t) || !Number.isFinite(rate) || !Number.isFinite(kernel)) continue
    const hour = Math.floor(t / 3600000) * 3600000
    const row = hours.get(hour) || { t: hour, rate: 0, kernel: 0, temp: 0, n: 0, tempN: 0 }
    row.rate += rate
    row.kernel += kernel
    row.n += 1
    if (sample.temp != null && Number.isFinite(Number(sample.temp))) {
      row.temp += Number(sample.temp)
      row.tempN += 1
    }
    hours.set(hour, row)
  }
  return [...hours.values()]
    .filter((row) => now >= row.t + 3600000 && row.n > 0)
    .sort((a, b) => b.t - a.t)
    .slice(0, 48)
    .map((row) => ({
      t: row.t,
      rate: Math.round((row.rate / row.n) * 100) / 100,
      kernel: Math.round(row.kernel / row.n),
      temp: row.tempN ? Math.round((row.temp / row.tempN) * 10) / 10 : null,
    }))
}

function saveDevices(devices) {
  writeJson(devicesPath, { devices })
}

function readLocalDevice(now) {
  let text = ''
  let mtime = 0
  try {
    const stat = fs.statSync(statusPath)
    mtime = stat.mtimeMs
    text = fs.readFileSync(statusPath, 'utf8')
  } catch {
    return null
  }
  noteMinute(text, now)
  const minute = /minute\s+(\d+)/.exec(text)
  const rate = /rate\s+([0-9]+(?:\.[0-9]+)?)/.exec(text)
  const lap = /lap\s+([0-9]+)/.exec(text)
  const kernel = /kernel\s+([0-9]+(?:\.[0-9]+)?)/.exec(text)
  const temp = /temp\s+([0-9]+|n\/a)/i.exec(text)
  const coin = /coin\s+([A-Z0-9]+)/.exec(text)
  const block = /block\s+(\d+)/.exec(text)
  const accepted = /accepted\s+(\d+)/.exec(text)
  const rejected = /rejected\s+(\d+)/.exec(text)
  const stale = /stale\s+(\d+)/.exec(text)
  const collecting = !minute && /collecting/.test(text)
  const fresh = now - mtime <= LOCAL_ONLINE_MS
  const wallet = readJson(walletPath, {})
  return {
    id: 'local',
    name: localName(wallet),
    coin: coin ? cleanCoin(coin[1]) : 'XNA',
    algorithm: 'kawpow',
    rateMhs: rate ? Number(rate[1]) : 0,
    kernelMs: kernel ? Number(kernel[1]) : 0,
    tempC: temp && temp[1].toLowerCase() !== 'n/a' ? Number(temp[1]) : null,
    lap: lap ? Number(lap[1]) : 0,
    minute: minute ? Number(minute[1]) : 0,
    block: block ? Number(block[1]) : 0,
    accepted: accepted ? Number(accepted[1]) : 0,
    rejected: rejected ? Number(rejected[1]) : 0,
    stale: stale ? Number(stale[1]) : 0,
    collecting,
    feeBps: configuredFeeBps(wallet),
    source: 'local',
    lastSeen: fresh ? now : mtime,
    online: fresh && /running/.test(text),
  }
}

function refreshDevices(now) {
  const devices = loadDevices().filter((device) => device && device.id && device.source !== 'local')
  const local = readLocalDevice(now)
  if (local) devices.unshift(local)
  const kept = devices
    .filter((device) => now - Number(device.lastSeen || 0) < 7 * DAY_MS)
    .slice(0, MAX_DEVICES)
  saveDevices(kept)
  return kept.map((device) => {
    const windowMs = device.source === 'local' ? LOCAL_ONLINE_MS : REMOTE_ONLINE_MS
    const online = now - Number(device.lastSeen || 0) <= windowMs && device.online !== false
    return { ...device, online }
  })
}

function coinRows(devices) {
  const map = new Map()
  for (const device of devices) {
    const coin = cleanCoin(device.coin)
    const row = map.get(coin) || { coin, devices: 0, online: 0, rateMhs: 0 }
    row.devices += 1
    if (device.online) {
      row.online += 1
      row.rateMhs += Number(device.rateMhs) || 0
    }
    map.set(coin, row)
  }
  return [...map.values()].sort((a, b) => b.online - a.online || a.coin.localeCompare(b.coin))
}

function xnaAmount(units, unit) {
  const value = Number(units)
  if (!Number.isFinite(value)) return null
  return value / unit
}

async function poolAccount(wallet) {
  const now = Date.now()
  if (walletCache.body && now - walletCache.at < 30000) return walletCache
  try {
    const response = await fetch(wallet.apiUrl, { signal: AbortSignal.timeout(8000) })
    if (!response.ok) throw new Error('pool HTTP ' + response.status)
    const body = await response.json()
    const unit = Number(wallet.unit) || 1e8
    const day = Array.isArray(body.sumrewards) ? body.sumrewards.find((row) => row.inverval === 86400) : null
    const account = {
      immature: xnaAmount(body.stats && body.stats.immature, unit),
      paid: xnaAmount(body.paymentsTotal, unit),
      day: day ? xnaAmount(day.reward, unit) : null,
      poolHashrateHs: Number(body.hashrate) || 0,
      workersOnline: Number(body.workersOnline) || 0,
      workersTotal: Number(body.workersTotal) || 0,
      updatedAt: body.updatedAt || now,
    }
    walletCache = { at: now, body: account, error: '' }
  } catch (error) {
    walletCache = { at: now, body: walletCache.body, error: error.message || 'pool unavailable' }
  }
  return walletCache
}

function summaryView(devices, wallet, account) {
  const online = devices.filter((device) => device.online)
  const coins = coinRows(devices)
  const now = Date.now()
  const samples = loadHistory()
  const local = devices.find((device) => device.source === 'local') || null
  return {
    now,
    devicesOnline: online.length,
    devicesTotal: devices.length,
    coinsOnline: coins.filter((coin) => coin.online > 0).length,
    rig: local
      ? {
          collecting: Boolean(local.collecting),
          rateMhs: local.rateMhs,
          kernelMs: local.kernelMs || 0,
          tempC: local.tempC == null ? null : local.tempC,
          minute: local.minute || 0,
          block: local.block || 0,
          accepted: local.accepted || 0,
          rejected: local.rejected || 0,
          stale: local.stale || 0,
          online: Boolean(local.online),
        }
      : null,
    series: rateSeries(samples, now),
    hours: finishedHours(samples, now),
    devices: devices.map((device) => ({
      id: device.id,
      name: device.name,
      coin: device.coin,
      algorithm: device.algorithm,
      rateMhs: device.rateMhs,
      kernelMs: device.kernelMs || 0,
      tempC: device.tempC == null ? null : device.tempC,
      lap: device.lap || 0,
      minute: device.minute || 0,
      block: Number.isFinite(device.block) ? device.block : null,
      accepted: Number.isFinite(device.accepted) ? device.accepted : null,
      rejected: Number.isFinite(device.rejected) ? device.rejected : null,
      stale: Number.isFinite(device.stale) ? device.stale : null,
      collecting: Boolean(device.collecting),
      feeBps: device.feeBps,
      source: device.source,
      lastSeen: device.lastSeen,
      online: device.online,
    })),
    coins,
    wallet: {
      coin: wallet.coin,
      address: wallet.address,
      poolName: wallet.poolName,
      accountUrl: wallet.accountUrl,
      publicFeeBps: wallet.publicFeeBps,
      feeBps: configuredFeeBps(wallet),
      immature: account.body ? account.body.immature : null,
      paid: account.body ? account.body.paid : null,
      day: account.body ? account.body.day : null,
      poolHashrateHs: account.body ? account.body.poolHashrateHs : 0,
      workersOnline: account.body ? account.body.workersOnline : 0,
      workersTotal: account.body ? account.body.workersTotal : 0,
      error: account.error,
    },
  }
}

function send(res, code, body, type) {
  const payload = Buffer.from(body)
  res.writeHead(code, {
    'Content-Type': type,
    'Content-Length': payload.length,
    'Cache-Control': 'no-store',
  })
  res.end(payload)
}

function sendJson(res, code, value) {
  send(res, code, JSON.stringify(value), 'application/json; charset=utf-8')
}

async function onReport(req, res) {
  const chunks = []
  let size = 0
  for await (const chunk of req) {
    size += chunk.length
    if (size > 4096) {
      sendJson(res, 413, { error: 'body too large' })
      return
    }
    chunks.push(chunk)
  }
  let body
  try {
    body = JSON.parse(Buffer.concat(chunks).toString('utf8'))
  } catch {
    sendJson(res, 400, { error: 'invalid json' })
    return
  }
  const rawId = String(body.id || '')
  const id = cleanText(body.id, 64)
  const name = cleanText(body.name, 64)
  if (!id || !name || /^local\b/i.test(rawId) || id.toLowerCase().startsWith('local')) {
    sendJson(res, 400, { error: 'id and name are required' })
    return
  }
  const rate = Number(body.rateMhs)
  const fee = Number(body.feeBps)
  const device = {
    id,
    name,
    coin: cleanCoin(body.coin),
    algorithm: cleanText(body.algorithm, 24).toLowerCase() || 'kawpow',
    rateMhs: Number.isFinite(rate) && rate >= 0 && rate < 1e7 ? rate : 0,
    feeBps: Number.isFinite(fee) && fee >= 0 && fee <= 10000 ? Math.round(fee) : 25,
    source: 'report',
    lastSeen: Date.now(),
    online: true,
  }
  const devices = loadDevices().filter((row) => row.id !== device.id && row.source !== 'local')
  if (devices.length >= MAX_DEVICES) {
    sendJson(res, 429, { error: 'device list is full' })
    return
  }
  devices.push(device)
  saveDevices(devices.slice(0, MAX_DEVICES))
  sendJson(res, 200, { ok: true })
}

const server = http.createServer(async (req, res) => {
  const rawUrl = req.url || '/'
  if (rawUrl.includes('..') || rawUrl.includes('\\') || rawUrl.includes('\0') || rawUrl.toLowerCase().includes('%2e')) {
    send(res, 403, 'forbidden', 'text/plain; charset=utf-8')
    return
  }
  const url = new URL(rawUrl, 'http://' + HOST)
  try {
    if (req.method === 'GET' && url.pathname === '/api/summary') {
      const wallet = readJson(walletPath, {})
      const devices = refreshDevices(Date.now())
      const account = await poolAccount(wallet)
      sendJson(res, 200, summaryView(devices, wallet, account))
      return
    }
    if (req.method === 'POST' && url.pathname === '/api/report') {
      await onReport(req, res)
      return
    }
    const rel = (url.pathname === '/' ? 'index.html' : url.pathname).replace(/^[/\\]+/, '')
    if (rel.includes('..') || rel.includes('\0') || rel.includes(':')) {
      send(res, 403, 'forbidden', 'text/plain; charset=utf-8')
      return
    }
    const file = path.resolve(publicDir, rel)
    if (file !== publicDir && !file.startsWith(publicDir + path.sep)) {
      send(res, 403, 'forbidden', 'text/plain; charset=utf-8')
      return
    }
    if (!fs.existsSync(file) || !fs.statSync(file).isFile()) {
      send(res, 404, 'not found', 'text/plain; charset=utf-8')
      return
    }
    const ext = path.extname(file)
    send(res, 200, fs.readFileSync(file), types[ext] || 'application/octet-stream')
  } catch (error) {
    sendJson(res, 500, { error: error.message || 'server error' })
  }
})

server.listen(PORT, HOST, () => {
  console.log('Dash Miner site http://' + HOST + ':' + PORT)
})
