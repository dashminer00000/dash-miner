const live = document.querySelector('#live')
const devicesOnline = document.querySelector('#devicesOnline')
const devicesTotal = document.querySelector('#devicesTotal')
const coinsOnline = document.querySelector('#coinsOnline')
const coinList = document.querySelector('#coinList')
const minuteLine = document.querySelector('#minuteLine')
const chart = document.querySelector('#chart')
const chartNote = document.querySelector('#chartNote')
const hourRows = document.querySelector('#hourRows')
const walletCoin = document.querySelector('#walletCoin')
const walletImmature = document.querySelector('#walletImmature')
const deviceRows = document.querySelector('#deviceRows')
const coinRows = document.querySelector('#coinRows')
const address = document.querySelector('#address')
const immature = document.querySelector('#immature')
const paid = document.querySelector('#paid')
const day = document.querySelector('#day')
const poolRate = document.querySelector('#poolRate')
const publicFee = document.querySelector('#publicFee')
const openAccount = document.querySelector('#openAccount')
const walletNote = document.querySelector('#walletNote')
const copyButton = document.querySelector('#copy')

function amount(value, coin) {
  if (value == null || Number.isNaN(Number(value))) return '—'
  return Number(value).toLocaleString(undefined, { maximumFractionDigits: 4 }) + ' ' + coin
}

function rate(value) {
  const n = Number(value) || 0
  return n.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 }) + ' MH/s'
}

function fee(bps) {
  const n = Number(bps) || 0
  if (n === 0) return '0%'
  return (n / 100).toLocaleString(undefined, { maximumFractionDigits: 2 }) + '%'
}

function row(cells) {
  const tr = document.createElement('tr')
  for (const cell of cells) {
    const td = document.createElement('td')
    td.textContent = cell.text
    if (cell.cls) td.className = cell.cls
    tr.appendChild(td)
  }
  return tr
}

function tempText(value) {
  if (value == null || Number.isNaN(Number(value))) return 'n/a'
  return Math.round(Number(value)) + ' C'
}

function drawSeries(points) {
  chart.replaceChildren()
  if (!points || points.length < 2) {
    chartNote.textContent = '5-minute series is not available yet'
    return
  }
  chartNote.textContent = 'average hash rate by 5 minutes, last 24 hours'
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  svg.setAttribute('viewBox', '0 0 640 180')
  svg.setAttribute('role', 'img')
  const rates = points.map((point) => Number(point.rate) || 0)
  let min = Math.min(...rates)
  let max = Math.max(...rates)
  if (max - min < 0.01) {
    min -= 0.5
    max += 0.5
  }
  const span = max - min
  const coords = points.map((point, index) => {
    const x = points.length === 1 ? 320 : (index / (points.length - 1)) * 600 + 20
    const y = 164 - ((Number(point.rate) - min) / span) * 140
    return x.toFixed(1) + ',' + y.toFixed(1)
  })
  const pointsAttr = coords.join(' ')
  if (!/^[0-9.,\s-]+$/.test(pointsAttr)) return
  const poly = document.createElementNS('http://www.w3.org/2000/svg', 'polyline')
  poly.setAttribute('fill', 'none')
  poly.setAttribute('stroke', '#7ee7ff')
  poly.setAttribute('stroke-width', '2')
  poly.setAttribute('points', pointsAttr)
  svg.appendChild(poly)
  chart.appendChild(svg)
}

function paint(data) {
  const wallet = data.wallet || {}
  const coin = wallet.coin || 'XNA'
  devicesOnline.textContent = String(data.devicesOnline ?? 0)
  devicesTotal.textContent = (data.devicesTotal ?? 0) + ' known'
  coinsOnline.textContent = String(data.coinsOnline ?? 0)
  const mining = (data.coins || []).filter((item) => item.online > 0).map((item) => item.coin)
  coinList.textContent = mining.length ? mining.join('  ') : 'none reporting'
  walletCoin.textContent = coin
  walletImmature.textContent = 'immature ' + amount(wallet.immature, coin)

  const rig = data.rig
  if (!rig || !rig.online) minuteLine.textContent = 'no minute sample'
  else if (rig.collecting) {
    minuteLine.textContent = 'collecting    block ' + (rig.block || '—') + '    temp ' + tempText(rig.tempC) +
      '    accepted ' + (rig.accepted || 0) + '    rejected ' + (rig.rejected || 0) + '    stale ' + (rig.stale || 0)
  } else {
    minuteLine.textContent = rate(rig.rateMhs) + '    kernel ' + Math.round(rig.kernelMs) + ' ms    temp ' + tempText(rig.tempC) +
      '    block ' + (rig.block || '—') + '    accepted ' + (rig.accepted || 0) + '    rejected ' + (rig.rejected || 0) +
      '    stale ' + (rig.stale || 0)
  }
  drawSeries(data.series && data.series.available ? data.series.points : [])

  hourRows.replaceChildren()
  if (!data.hours || !data.hours.length) {
    hourRows.appendChild(row([{ text: 'No finished hour yet' }]))
  } else {
    for (const hour of data.hours) {
      hourRows.appendChild(row([
        { text: new Date(hour.t).toLocaleString() },
        { text: rate(hour.rate), cls: 'num' },
        { text: Math.round(hour.kernel) + ' ms', cls: 'num' },
        { text: tempText(hour.temp), cls: 'num' },
      ]))
    }
  }

  deviceRows.replaceChildren()
  if (!data.devices || !data.devices.length) {
    deviceRows.appendChild(row([{ text: 'No devices reporting', cls: '' }]))
  } else {
    for (const device of data.devices) {
      const deviceRate = device.collecting ? 'collecting' : rate(device.rateMhs)
      const shareText = (value) => value == null ? '—' : String(value)
      deviceRows.appendChild(row([
        { text: device.name || device.id },
        { text: device.coin + '  ' + (device.algorithm || ''), cls: 'num' },
        { text: device.block ? String(device.block) : '—', cls: 'num' },
        { text: deviceRate, cls: 'num' },
        { text: tempText(device.tempC), cls: 'num' },
        { text: shareText(device.accepted), cls: 'num' },
        { text: shareText(device.rejected), cls: 'num' },
        { text: shareText(device.stale), cls: 'num' },
        { text: fee(device.feeBps), cls: 'num' },
        { text: device.online ? 'online' : 'offline', cls: device.online ? 'on' : 'off' },
      ]))
    }
  }

  coinRows.replaceChildren()
  if (!data.coins || !data.coins.length) {
    coinRows.appendChild(row([{ text: 'No coins' }]))
  } else {
    for (const item of data.coins) {
      coinRows.appendChild(row([
        { text: item.coin },
        { text: String(item.online) + ' online / ' + item.devices, cls: 'num' },
        { text: rate(item.rateMhs), cls: 'num' },
      ]))
    }
  }

  address.textContent = wallet.address || '—'
  immature.textContent = amount(wallet.immature, coin)
  paid.textContent = amount(wallet.paid, coin)
  day.textContent = amount(wallet.day, coin)
  const hs = Number(wallet.poolHashrateHs) || 0
  poolRate.textContent = (hs / 1e6).toLocaleString(undefined, { maximumFractionDigits: 2 }) + ' MH/s'
  publicFee.textContent = fee(wallet.publicFeeBps)
  if (wallet.accountUrl) openAccount.href = wallet.accountUrl
  walletNote.textContent = wallet.error
    ? 'Pool account unavailable. ' + wallet.error
    : 'Address is stored on this site only. Shares submit at a ' + fee(wallet.feeBps) + ' fee.'
  live.textContent = 'updated ' + new Date(data.now).toLocaleTimeString()
}

async function tick() {
  try {
    const response = await fetch('/api/summary', { cache: 'no-store' })
    if (!response.ok) throw new Error('HTTP ' + response.status)
    paint(await response.json())
  } catch (error) {
    live.textContent = 'offline'
    live.title = error.message
  }
}

copyButton.addEventListener('click', async () => {
  const text = address.textContent.trim()
  if (!text || text === '—') return
  try {
    await navigator.clipboard.writeText(text)
    copyButton.textContent = 'Copied'
  } catch {
    copyButton.textContent = 'Copy failed'
  }
  setTimeout(() => { copyButton.textContent = 'Copy address' }, 1200)
})

tick()
setInterval(tick, 2000)
