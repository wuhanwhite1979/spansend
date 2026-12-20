// SpanSend Global Web - UI Controller, Mobile Safari PWA & Creem/Paddle Pro Relay Integration
import { BILLING_CONFIG, resolveCheckoutUrl } from './billing.js?v=1.0.2';
import { SpanSendClient, decodeBridgeConfig, encodeBridgeConfig } from './client.js?v=1.0.2';
import { renderQrToCanvas } from './qr.js?v=1.0.2';
import { formatBytes, isAttachment, triggerBrowserDownload } from './transfers.js?v=1.0.2';

const $ = (id) => document.getElementById(id);
const WEB_VERSION = '1.0.2';
const WEB_BUILD = 3;
const WEB_VERSION_LABEL = `v${WEB_VERSION}`;
const WEB_VERSION_FULL = `SpanSend Global Web v${WEB_VERSION} (Build ${WEB_BUILD})`;

document.querySelectorAll('[data-web-version]').forEach((el) => {
  el.textContent = WEB_VERSION_LABEL;
});
document.querySelectorAll('[data-web-version-full]').forEach((el) => {
  el.textContent = WEB_VERSION_FULL;
});

const isMobileViewport = () => window.matchMedia('(max-width: 780px)').matches;

let toastTimer = null;
function showToast(msg) {
  const el = $('toast');
  el.textContent = msg;
  el.classList.remove('hidden');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.add('hidden'), 3400);
}

function sendDesktopNotification(title, body) {
  if (!('Notification' in window)) return;
  if (Notification.permission === 'granted' && document.hidden) {
    try {
      new Notification(title, { body, icon: './icons/icon-192.png' });
    } catch {}
  }
}

const client = new SpanSendClient({
  onChange: () => scheduleRender(),
  onToast: (m) => showToast(m),
  onIncomingNotify: (title, body) => sendDesktopNotification(title, body),
  onTrialExpired: () => openProModal(),
});

function formatCountdown(sec) {
  const s = Math.max(0, Math.floor(sec));
  const mm = String(Math.floor(s / 60)).padStart(2, '0');
  const ss = String(s % 60).padStart(2, '0');
  return `${mm}:${ss}`;
}

function syncTrialButtons() {
  const active = client.trialActive;
  const rem = active ? formatCountdown(client.trialRemainingSec) : '';
  const sideBtn = $('btnProRelay');
  if (sideBtn) {
    sideBtn.textContent = active ? `⚡ Pro Trial · ${rem}` : '⚡ Pro Relay';
  }
  const proBtn = $('btnProStartTrial');
  if (proBtn && !proBtn.dataset.loading) {
    if (client.hasPermanentTurn) {
      proBtn.textContent = '✓ Custom / Pro TURN Already Active';
      proBtn.disabled = true;
    } else if (active) {
      proBtn.textContent = `⚡ Pro TURN Trial Active · ${rem} left (Click to Stop)`;
      proBtn.disabled = false;
    } else {
      proBtn.textContent = '⚡ Try Pro TURN Free (10 min · No Card)';
      proBtn.disabled = false;
    }
  }
  const diagBtn = $('btnDiagTrial');
  if (diagBtn && !diagBtn.dataset.loading) {
    diagBtn.classList.toggle('hidden', client.hasPermanentTurn);
    diagBtn.textContent = active ? `⚡ Trial · ${rem} (Stop)` : '⚡ Try Pro TURN (10m)';
  }
}

async function handleTrialButtonClick(btn) {
  if (client.trialActive) {
    client.stopProTrial({ expired: false });
    syncTrialButtons();
    if (!$('modalDiag').classList.contains('hidden')) updateDiagModal();
    return;
  }
  if (btn) {
    btn.dataset.loading = '1';
    btn.disabled = true;
    btn.textContent = 'Activating 10-min Pro TURN…';
  }
  try {
    await client.startProTrial();
    closeModal('modalPro');
  } catch (err) {
    showToast(err.message || 'Could not start Pro TURN trial');
  } finally {
    if (btn) {
      delete btn.dataset.loading;
      btn.disabled = false;
    }
    syncTrialButtons();
    if (!$('modalDiag').classList.contains('hidden')) updateDiagModal();
  }
}

setInterval(() => {
  if (!client.trialActive) return;
  syncTrialButtons();
  if (!$('modalDiag').classList.contains('hidden')) updateDiagModal();
}, 1000);

let renderQueued = false;
function scheduleRender() {
  if (renderQueued) return;
  renderQueued = true;
  requestAnimationFrame(() => {
    renderQueued = false;
    render();
  });
}

let lastMsgCount = 0;
let lastActiveChat = null;
let mobileChatOpen = false;
let selectMode = false;
const selectedMsgIds = new Set();
let forwardDraft = { msgs: [], merged: false, targets: new Set() };
let billingCycle = 'yearly'; // 'yearly' | 'monthly'

function formatTime(ts) {
  const d = new Date(ts);
  const hh = String(d.getHours()).padStart(2, '0');
  const mm = String(d.getMinutes()).padStart(2, '0');
  const today = new Date();
  if (d.toDateString() === today.toDateString()) return `${hh}:${mm}`;
  return `${d.getMonth() + 1}/${d.getDate()} ${hh}:${mm}`;
}

function safeHost(urlStr) {
  try { return new URL(urlStr).host; } catch { return String(urlStr || ''); }
}

function syncMobileView() {
  const shell = $('appShell');
  const hasActive = Boolean(client.activeChat && client.friends[client.activeChat]);
  if (!hasActive) mobileChatOpen = false;
  shell.classList.toggle('mobile-chat-open', mobileChatOpen && hasActive);
}

function render() {
  const online = client.mqttOnline;
  const setupMode = !client.registered;
  $('setupScreen').classList.toggle('hidden', !setupMode);
  $('appShell').classList.toggle('hidden', setupMode);

  const pillHtml = online
    ? `<span class="dot online"></span><span>Signaling online (${escapeHtml(safeHost(client.config.mqttUrl))})</span>`
    : `<span class="dot warn"></span><span>Connecting to signaling…</span>`;

  $('setupMqttPill').innerHTML = pillHtml;
  $('mqttPill').innerHTML = pillHtml;

  if (setupMode) {
    $('btnRegister').disabled = !online;
    return;
  }

  $('myNick').textContent = client.nick || client.account;
  $('myAccount').textContent = `ID: ${client.account}`;
  syncTrialButtons();

  // Pairing Requests
  const reqEntries = Object.entries(client.requests);
  $('requestsSection').classList.toggle('hidden', reqEntries.length === 0);
  $('reqCount').textContent = String(reqEntries.length);
  $('requestsList').innerHTML = reqEntries.map(([id, name]) => `
    <div class="request-card">
      <div class="rq-title">${escapeHtml(name)}</div>
      <div class="rq-sub">ID: ${escapeHtml(client.numbers[id] || 'Unknown')}</div>
      <div class="rq-btns">
        <button class="btn btn-primary btn-sm" data-approve="${escapeAttr(id)}">Accept</button>
        <button class="btn btn-ghost btn-sm" data-reject="${escapeAttr(id)}">Decline</button>
      </div>
    </div>
  `).join('');

  // Paired Devices / Contacts
  const friendEntries = Object.entries(client.friends);
  $('friendCount').textContent = String(friendEntries.length);
  if (friendEntries.length === 0) {
    $('contactsList').innerHTML = `<div style="padding:18px 10px;font-size:12.5px;color:var(--muted);text-align:center">No paired devices yet. Tap <strong>QR Code</strong> or <strong>+ Pair Device</strong> above.</div>`;
  } else {
    $('contactsList').innerHTML = friendEntries.map(([id, name]) => {
      const live = client.net.live.has(id);
      const relayed = client.net.isRelayed(id);
      const unread = client.unread[id] || 0;
      const active = client.activeChat === id;
      const num = client.numbers[id] ? `ID ${client.numbers[id]}` : id.slice(0, 8);
      const statusText = live
        ? 'Direct P2P'
        : relayed
          ? 'Encrypted Relay'
          : client.net.sessions.has(id)
            ? 'Negotiating P2P…'
            : num;
      const dotCls = live ? 'up' : relayed ? 'relay' : '';
      return `
        <div class="contact-item ${active ? 'active' : ''}" data-chat="${escapeAttr(id)}">
          <div class="avatar">
            ${escapeHtml((name || '?').slice(0, 1))}
            <span class="live-dot ${dotCls}"></span>
          </div>
          <div class="contact-meta">
            <div class="contact-name">${escapeHtml(name)}</div>
            <div class="contact-sub">${escapeHtml(statusText)}</div>
          </div>
          ${unread > 0 ? `<span class="badge">${unread}</span>` : ''}
        </div>
      `;
    }).join('');
  }

  syncMobileView();

  // Active Chat
  const peerId = client.activeChat && client.friends[client.activeChat] ? client.activeChat : null;
  $('emptyChat').classList.toggle('hidden', Boolean(peerId));
  $('activeChatWrap').classList.toggle('hidden', !peerId);

  if (!peerId) return;

  if (peerId !== lastActiveChat && selectMode) {
    exitSelectMode(false);
  }

  const peerName = client.friends[peerId];
  const peerNum = client.numbers[peerId];
  const isLive = client.net.live.has(peerId);
  const isRelayed = client.net.isRelayed(peerId);
  const isNegotiating = client.net.sessions.has(peerId);
  const diag = client.net.getDiagnostics(peerId);
  $('peerTitle').textContent = peerNum ? `${peerName} (${peerNum})` : peerName;
  $('peerStatus').innerHTML = isLive
    ? `<span class="dot online"></span><span>${client.trialActive ? `Direct / Pro TURN Trial (${formatCountdown(client.trialRemainingSec)} left)` : 'Direct P2P · Full-speed local/direct transfer'}</span>`
    : isRelayed
      ? `<span class="dot relay"></span><span>Encrypted MQTT Relay · Firewall fallback active${!client.hasEffectiveTurn ? ' · <a href="#" data-start-trial="1" style="color:var(--jade);font-weight:700;text-decoration:underline">Try 10m Pro TURN Free</a>' : ''}</span>`
      : isNegotiating
        ? `<span class="dot warn"></span><span>Establishing P2P (auto-fallback in 6s · local ${diag.local.total} / peer ${diag.remote.total})</span>`
        : `<span class="dot"></span><span>${escapeHtml(diag.lastEvent || 'Waiting for peer online (sending wakes connection)')}</span>`;
  if (!$('modalDiag').classList.contains('hidden')) updateDiagModal();

  $('selectBar').classList.toggle('hidden', !selectMode);
  $('composerBox').classList.toggle('hidden', selectMode);
  if (selectMode) {
    $('selectCount').textContent = `${selectedMsgIds.size} selected`;
    $('btnSelectFwdSingle').disabled = selectedMsgIds.size === 0;
    $('btnSelectFwdMerged').disabled = selectedMsgIds.size === 0;
  }

  // Save dir banner (Chrome / Edge desktop only; hidden on iOS Safari)
  const supportsDir = Boolean(window.showDirectoryPicker);
  $('dirBanner').classList.toggle('hidden', !supportsDir);
  if (supportsDir) {
    const dirName = client.transfers.saveDirName;
    $('dirBannerText').textContent = dirName
      ? `Pinned save folder: "${dirName}" — incoming files stream directly to disk (zero RAM)`
      : `Direct disk streaming: pin a save folder for 1-click large file saves`;
    $('btnClearDir').classList.toggle('hidden', !dirName);
  }

  // Messages
  const list = client.history(peerId);
  const msgEl = $('messagesList');
  const nearBottom = msgEl.scrollHeight - msgEl.scrollTop - msgEl.clientHeight < 120;

  msgEl.innerHTML = list.map((m) => renderMessage(m)).join('');
  if (peerId !== lastActiveChat || (list.length !== lastMsgCount && nearBottom)) {
    msgEl.scrollTop = msgEl.scrollHeight;
  }
  lastActiveChat = peerId;
  lastMsgCount = list.length;
}

function renderMessage(m) {
  const mine = m.from === client.me;
  const pending = mine && client.isPendingMsg(m.id);
  const timeStr = formatTime(m.at);
  const cls = mine ? 'mine' : 'theirs';

  if (m.kind === 'gone') {
    return `<div class="msg-row ${cls}"><div class="msg-bubble" style="color:var(--muted);font-style:italic">Message recalled</div></div>`;
  }

  const checked = selectedMsgIds.has(m.id) ? 'checked' : '';
  const fwdLinks = `
    <button class="copy-link" data-forward-msg="${escapeAttr(m.id)}">Forward</button>
    <button class="copy-link" data-select-msg="${escapeAttr(m.id)}">Select</button>
  `;
  const wrapRow = (innerHtml) => selectMode
    ? `<div class="msg-select-wrap ${cls}"><input type="checkbox" class="msg-check" data-toggle-select="${escapeAttr(m.id)}" ${checked} />${innerHtml}</div>`
    : innerHtml;

  if (m.kind === 'text') {
    return wrapRow(`
      <div class="msg-row ${cls}">
        <div class="msg-bubble">${escapeHtml(m.body)}</div>
        <div class="msg-meta">
          <span>${timeStr}</span>
          ${pending ? '<span>Queued…</span>' : mine ? '<span>Delivered</span>' : ''}
          <button class="copy-link" data-copy-msg="${escapeAttr(m.id)}">Copy</button>
          ${fwdLinks}
        </div>
      </div>
    `);
  }

  if (m.kind === 'image') {
    if (!m.body) {
      return `<div class="msg-row ${cls}"><div class="msg-bubble" style="color:var(--muted)">[Image cache cleared]</div></div>`;
    }
    const src = `data:image/jpeg;base64,${m.body}`;
    return wrapRow(`
      <div class="msg-row ${cls}">
        <div class="msg-bubble" style="padding:6px">
          <img class="msg-img" src="${src}" alt="Photo" data-open-img="${escapeAttr(m.id)}" />
        </div>
        <div class="msg-meta">
          <span>${timeStr}</span>
          ${pending ? '<span>Queued…</span>' : mine ? '<span>Delivered</span>' : ''}
          <button class="copy-link" data-dl-img="${escapeAttr(m.id)}">Save</button>
          ${fwdLinks}
        </div>
      </div>
    `);
  }

  if (m.kind === 'audio') {
    return wrapRow(`
      <div class="msg-row ${cls}">
        <div class="msg-bubble">🎤 Voice message (${m.seconds || 1}s)</div>
        <div class="msg-meta"><span>${timeStr}</span>${fwdLinks}</div>
      </div>
    `);
  }

  if (isAttachment(m)) {
    const ext = (m.body.split('.').pop() || 'FILE').slice(0, 4).toUpperCase();
    const canFwd = client.transfers.canForwardAttachment(m);
    if (mine) {
      const st = client.transfers.getOutboundStatus(m);
      return wrapRow(`
        <div class="msg-row mine">
          <div class="file-card">
            <div class="file-head">
              <div class="file-icon">${escapeHtml(ext)}</div>
              <div class="file-info">
                <div class="file-name">${escapeHtml(m.body)}</div>
                <div class="file-size">${formatBytes(m.size)}</div>
              </div>
            </div>
            <div class="progress-track"><div class="progress-fill" style="width:${st.pct}%"></div></div>
            <div class="file-status">
              <span>${escapeHtml(st.text)}</span>
              ${st.speed ? `<span>${escapeHtml(st.speed)}</span>` : ''}
            </div>
          </div>
          <div class="msg-meta">
            <span>${timeStr}</span>
            ${pending ? '<span>Notifying peer…</span>' : ''}
            ${canFwd ? fwdLinks : ''}
          </div>
        </div>
      `);
    } else {
      const st = client.transfers.getInboundStatus(m);
      let btnLabel = 'Receive';
      if (st.state === 'running') btnLabel = 'Pause';
      else if (st.state === 'checking') btnLabel = 'Verifying…';
      else if (st.state === 'done') btnLabel = st.savedToDisk ? 'Saved to Disk' : 'Save Again';
      return wrapRow(`
        <div class="msg-row theirs">
          <div class="file-card">
            <div class="file-head">
              <div class="file-icon">${escapeHtml(ext)}</div>
              <div class="file-info">
                <div class="file-name">${escapeHtml(m.body)}</div>
                <div class="file-size">${formatBytes(m.size)}</div>
              </div>
            </div>
            <div class="progress-track"><div class="progress-fill" style="width:${st.pct}%"></div></div>
            <div class="file-status">
              <span>${escapeHtml(st.text)}</span>
              ${st.speed ? `<span>${escapeHtml(st.speed)}</span>` : ''}
            </div>
            <div class="file-actions">
              <button class="btn ${st.state === 'done' ? 'btn-soft' : 'btn-primary'} btn-sm" data-dl-file="${escapeAttr(m.id)}" ${st.state === 'checking' || (st.state === 'done' && st.savedToDisk) ? 'disabled' : ''}>${btnLabel}</button>
              ${st.state === 'idle' && window.showSaveFilePicker ? `<button class="btn btn-ghost btn-sm" data-dl-pick="${escapeAttr(m.id)}">Save As…</button>` : ''}
            </div>
          </div>
          <div class="msg-meta">
            <span>${timeStr}</span>
            ${canFwd ? fwdLinks : ''}
          </div>
        </div>
      `);
    }
  }
  return '';
}

function escapeHtml(s) {
  return String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}
function escapeAttr(s) { return escapeHtml(s); }

// --- Modal helpers ---
function openModal(id) { $(id).classList.remove('hidden'); }
function closeModal(id) { $(id).classList.add('hidden'); }

document.querySelectorAll('[data-close]').forEach((btn) => {
  btn.addEventListener('click', () => closeModal(btn.dataset.close));
});
document.querySelectorAll('.modal-backdrop').forEach((bg) => {
  bg.addEventListener('click', (e) => { if (e.target === bg) bg.classList.add('hidden'); });
});

function showMyQrModal() {
  if (!client.registered) return;
  const text = client.qrText;
  renderQrToCanvas($('myQrCanvas'), text, { sizePx: 240 });
  $('qrAccountLabel').textContent = `SpanSend ID: ${client.account} (${client.nick})`;
  $('qrRawText').textContent = text;
  openModal('modalQr');
}

function showSettingsModal() {
  $('cfgToken').value = '';
  $('cfgNick').value = client.nick || '';
  $('cfgMqtt').value = client.config.mqttUrl || 'wss://relay.minicastai.com/mqtt';
  $('cfgMqttUser').value = client.config.mqttUser || '';
  $('cfgMqttPass').value = client.config.mqttPass || '';
  $('cfgStun').value = (client.config.stunUrls || []).join('\n');
  $('cfgTurnUrl').value = client.config.turnUrl || '';
  $('cfgTurnUser').value = client.config.turnUser || '';
  $('cfgTurnPass').value = client.config.turnPass || '';
  $('cfgForceTurn').checked = Boolean(client.config.forceTurn && client.hasEffectiveTurn);
  openModal('modalSettings');
}

function updateProModalCycle() {
  $('btnCycleYearly').classList.toggle('active', billingCycle === 'yearly');
  $('btnCycleMonthly').classList.toggle('active', billingCycle === 'monthly');
  $('proPriceLabel').innerHTML = billingCycle === 'yearly'
    ? '$19 / yr ($1.58/mo) <s style="font-size:11.5px;color:var(--muted);font-weight:500">$39</s>'
    : '$2.99 / mo <s style="font-size:11.5px;color:var(--muted);font-weight:500">$4.99</s>';
  syncTrialButtons();
}

function openProModal() {
  updateProModalCycle();
  openModal('modalPro');
}

function launchCheckout(provider, plan) {
  const url = resolveCheckoutUrl(provider, plan);
  if (url) {
    window.open(url, '_blank', 'noopener,noreferrer');
    return;
  }
  showToast(`Pro Relay checkout is opening soon — email ${BILLING_CONFIG.salesEmail} for early access.`);
}

// --- Event Wiring ---
$('btnRegister').addEventListener('click', async () => {
  const btn = $('btnRegister');
  btn.disabled = true;
  btn.textContent = 'Checking ID…';
  try {
    await client.register($('regAccount').value, $('regNick').value);
    if ('Notification' in window && Notification.permission === 'default') {
      Notification.requestPermission().catch(() => {});
    }
    showToast('Identity created! Tap QR Code to pair your phone or another browser.');
  } catch (err) {
    showToast(err.message || 'Registration failed');
  } finally {
    btn.disabled = false;
    btn.textContent = 'Create Device Identity';
  }
});

$('btnMyQr').addEventListener('click', showMyQrModal);
$('btnEmptyQr').addEventListener('click', showMyQrModal);

$('btnCopyQrText').addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText(client.qrText);
    showToast('Copied LX3 pairing card');
  } catch {
    showToast('Copy failed — select text manually');
  }
});

$('btnDownloadQr').addEventListener('click', () => {
  const url = $('myQrCanvas').toDataURL('image/png');
  triggerBrowserDownload(url, `SpanSend-${client.account}-QR.png`);
});

$('btnAddFriend').addEventListener('click', () => openModal('modalAdd'));
$('btnEmptyAdd').addEventListener('click', () => openModal('modalAdd'));

$('btnDoAddNumber').addEventListener('click', async () => {
  const btn = $('btnDoAddNumber');
  btn.disabled = true;
  btn.textContent = 'Searching online…';
  try {
    const res = await client.addByNumber($('addNumberInput').value);
    $('addNumberInput').value = '';
    closeModal('modalAdd');
    showToast(res);
  } catch (err) {
    showToast(err.message || 'Pairing failed');
  } finally {
    btn.disabled = false;
    btn.textContent = 'Find & Send Pairing Request';
  }
});

$('btnDoAddCard').addEventListener('click', () => {
  try {
    const res = client.addByCard($('addCardInput').value);
    $('addCardInput').value = '';
    closeModal('modalAdd');
    showToast(res);
  } catch (err) {
    showToast(err.message || 'Invalid LX3 card');
  }
});

$('btnSettings').addEventListener('click', showSettingsModal);
$('btnSetupSettings').addEventListener('click', showSettingsModal);

$('btnProRelay').addEventListener('click', openProModal);
$('btnSetupPro').addEventListener('click', openProModal);
$('btnEmptyPro').addEventListener('click', openProModal);
$('btnProStartTrial').addEventListener('click', () => handleTrialButtonClick($('btnProStartTrial')));
$('peerStatus').addEventListener('click', (e) => {
  const link = e.target.closest('[data-start-trial]');
  if (!link) return;
  e.preventDefault();
  handleTrialButtonClick(null);
});
$('btnCycleYearly').addEventListener('click', () => { billingCycle = 'yearly'; updateProModalCycle(); });
$('btnCycleMonthly').addEventListener('click', () => { billingCycle = 'monthly'; updateProModalCycle(); });
$('btnCheckoutCreem').addEventListener('click', () => launchCheckout('creem', billingCycle));
$('btnCheckoutPaddle').addEventListener('click', () => launchCheckout('paddle', billingCycle));
$('btnCheckoutTeamCreem').addEventListener('click', () => launchCheckout('creem', 'team'));
$('btnCheckoutTeamPaddle').addEventListener('click', () => launchCheckout('paddle', 'team'));
$('btnProHaveToken').addEventListener('click', () => {
  closeModal('modalPro');
  showSettingsModal();
  $('cfgToken').focus();
});

function saveSettingsFromModal({ toastMsg } = {}) {
  const mqttUrl = $('cfgMqtt').value.trim() || 'wss://relay.minicastai.com/mqtt';
  const stunUrls = $('cfgStun').value.split('\n').map((s) => s.trim()).filter(Boolean);
  const newNick = $('cfgNick').value.trim();
  const turnUrl = $('cfgTurnUrl').value.trim();
  const forceTurn = Boolean($('cfgForceTurn').checked && (turnUrl || client.trialActive));
  if ($('cfgForceTurn').checked && !turnUrl && !client.trialActive) {
    $('cfgForceTurn').checked = false;
  }
  if (client.registered && newNick && newNick !== client.nick) client.rename(newNick);
  client.updateConfig(
    {
      mqttUrl,
      mqttUser: $('cfgMqttUser').value.trim(),
      mqttPass: $('cfgMqttPass').value,
      stunUrls,
      turnUrl,
      turnUser: $('cfgTurnUser').value.trim(),
      turnPass: $('cfgTurnPass').value,
      forceTurn,
    },
    toastMsg ? { toastMsg } : undefined
  );
  closeModal('modalSettings');
}

$('btnImportToken').addEventListener('click', () => {
  try {
    const cfg = decodeBridgeConfig($('cfgToken').value);
    if (cfg.mqtt != null) $('cfgMqtt').value = cfg.mqtt;
    if (cfg.mqttUser != null) $('cfgMqttUser').value = cfg.mqttUser;
    if (cfg.mqttPass != null) $('cfgMqttPass').value = cfg.mqttPass;
    if (cfg.turn != null) $('cfgTurnUrl').value = cfg.turn;
    if (cfg.turnUser != null) $('cfgTurnUser').value = cfg.turnUser;
    if (cfg.turnPass != null) $('cfgTurnPass').value = cfg.turnPass;
    saveSettingsFromModal({ toastMsg: 'MC-CFG token applied — exiting fallback & reconnecting via WebRTC…' });
  } catch (err) {
    showToast(err.message || 'Invalid MC-CFG token');
  }
});

$('btnExportToken').addEventListener('click', async () => {
  const token = encodeBridgeConfig({
    mqtt: $('cfgMqtt').value,
    mqttUser: $('cfgMqttUser').value,
    mqttPass: $('cfgMqttPass').value,
    turn: $('cfgTurnUrl').value,
    turnUser: $('cfgTurnUser').value,
    turnPass: $('cfgTurnPass').value,
  });
  $('cfgToken').value = token;
  try {
    await navigator.clipboard.writeText(token);
    showToast('Copied MC-CFG token (paste into Android or Safari)');
  } catch {
    showToast('Generated MC-CFG token in input box');
  }
});

$('btnSaveSettings').addEventListener('click', () => saveSettingsFromModal());

$('btnExportBackup').addEventListener('click', () => {
  const blob = new Blob([client.exportBackupJson()], { type: 'application/json' });
  const url = URL.createObjectURL(blob);
  triggerBrowserDownload(url, `SpanSend-Web-${client.account || 'backup'}.json`);
  setTimeout(() => URL.revokeObjectURL(url), 5000);
  showToast('Exported identity & contacts backup JSON');
});

$('btnImportBackup').addEventListener('click', () => $('backupInput').click());
$('btnSetupImport').addEventListener('click', () => $('backupInput').click());
$('backupInput').addEventListener('change', async (e) => {
  const file = e.target.files?.[0];
  e.target.value = '';
  if (!file) return;
  try {
    client.importBackupJson(await file.text());
    closeModal('modalSettings');
    showToast('Identity backup restored');
  } catch (err) {
    showToast(err.message || 'Invalid backup file');
  }
});

// Pick save dir
async function handlePickDir() {
  try {
    const name = await client.transfers.pickSaveDirectory();
    showToast(`Default save folder set to "${name}"`);
  } catch (err) {
    if (err && err.name !== 'AbortError') showToast(err.message || 'Folder selection unavailable');
  }
}
$('btnPickDir').addEventListener('click', handlePickDir);
$('btnPickDirFooter').addEventListener('click', handlePickDir);
$('btnClearDir').addEventListener('click', () => {
  client.transfers.clearSaveDirectory();
  showToast('Unpinned save folder');
});

// Sidebar delegations
$('requestsList').addEventListener('click', (e) => {
  const app = e.target.closest('[data-approve]');
  if (app) {
    client.approveRequest(app.dataset.approve);
    if (isMobileViewport()) mobileChatOpen = true;
    scheduleRender();
    return;
  }
  const rej = e.target.closest('[data-reject]');
  if (rej) client.rejectRequest(rej.dataset.reject);
});

$('contactsList').addEventListener('click', (e) => {
  const row = e.target.closest('[data-chat]');
  if (row) {
    if (isMobileViewport()) mobileChatOpen = true;
    client.selectChat(row.dataset.chat);
  }
});

$('btnMobileBack').addEventListener('click', () => {
  mobileChatOpen = false;
  syncMobileView();
});

function updateDiagModal() {
  const peerId = client.activeChat;
  if (!peerId || !client.friends[peerId]) return;
  const d = client.net.getDiagnostics(peerId);
  const lines = [
    `Web Version: ${WEB_VERSION_FULL}`,
    `Signaling: ${d.mqttUrl} (${d.mqttOnline ? 'Online' : 'Offline'})`,
    `Transport: ${d.live ? 'Direct P2P (OPEN)' : d.relayed ? 'Encrypted MQTT Relay (E2EE Fallback)' : d.hasSession ? 'Negotiating P2P' : 'Idle'}`,
    `Peer Relay Support: ${d.relayCapable ? 'Supported' : 'Not detected yet'}`,
    `Role: ${d.role}`,
    `Last Peer Signal: ${d.heardAgeSec == null ? 'None yet' : `${d.heardAgeSec}s ago`}`,
    `WebRTC ICE / Conn: ${d.iceState} / ${d.connState} (gathering: ${d.gatheringState})`,
    `Local Candidates: ${d.local.total} (srflx=${d.local.srflx}, host=${d.local.host}, relay=${d.local.relay} | IPv4=${d.local.ipv4}, IPv6=${d.local.ipv6}, mDNS=${d.local.mdns})`,
    ...(d.local.srflxAddrs.length ? [`Local Public Addr: ${d.local.srflxAddrs.join(', ')}`] : []),
    `Peer Candidates: ${d.remote.total} (srflx=${d.remote.srflx}, host=${d.remote.host}, relay=${d.remote.relay} | IPv4=${d.remote.ipv4}, IPv6=${d.remote.ipv6})`,
    ...(d.remote.srflxAddrs.length ? [`Peer Public Addr: ${d.remote.srflxAddrs.join(', ')}`] : []),
    `TURN Relay: ${client.trialActive ? `Pro Trial Active (${formatCountdown(client.trialRemainingSec)} left · Singapore)` : d.hasTurn ? (d.forceTurn ? 'Configured (Force TURN — relay only)' : 'Configured (Auto P2P + TURN)') : 'Not configured (using encrypted MQTT fallback)'}`,
    `ICE Policy: ${d.icePolicy}`,
    `Last Event: ${d.lastEvent}`,
  ];
  $('diagText').textContent = lines.join('\n');
  syncTrialButtons();
  const ftBtn = $('btnDiagForceTurn');
  if (ftBtn) {
    ftBtn.textContent = d.forceTurn ? 'Force TURN: ON' : 'Force TURN: OFF';
    ftBtn.classList.toggle('btn-pro', d.forceTurn);
    ftBtn.classList.toggle('btn-ghost', !d.forceTurn);
  }
  let tip = '';
  if (d.live && d.forceTurn) {
    tip = 'Force TURN mode is ON — all traffic is forced through your TURN relay for throughput verification.';
  } else if (d.live) {
    tip = 'Direct P2P channel is open — files and messages transfer directly at full speed.';
  } else if (d.relayed) {
    tip = 'Direct P2P was blocked by NAT/firewall, so encrypted MQTT relay is active. For large cross-network files, configure a TURN relay or upgrade to Pro Relay.';
  } else if (!d.heardRecently) {
    tip = 'Waiting for peer signaling response. Keep SpanSend open on the peer device or click Force Reconnect.';
  } else {
    tip = 'Attempting direct WebRTC P2P; if blocked for 6 seconds, it will automatically fall back to encrypted MQTT relay.';
  }
  $('diagTip').textContent = tip;
}

// Chat header actions
$('btnDiag').addEventListener('click', () => {
  updateDiagModal();
  openModal('modalDiag');
});
$('btnDiagReconnect').addEventListener('click', () => {
  client.reconnectPeer(client.activeChat);
  updateDiagModal();
});
$('btnDiagTrial').addEventListener('click', () => handleTrialButtonClick($('btnDiagTrial')));
$('btnDiagForceTurn').addEventListener('click', () => {
  try {
    client.setForceTurn(!client.config.forceTurn);
    updateDiagModal();
  } catch (err) {
    showToast(err.message || 'Configure TURN relay first');
    closeModal('modalDiag');
    showSettingsModal();
    $('cfgToken').focus();
  }
});
$('btnDiagOpenTurn').addEventListener('click', () => {
  closeModal('modalDiag');
  showSettingsModal();
});
$('btnReconnect').addEventListener('click', () => client.reconnectPeer(client.activeChat));
$('btnClearChat').addEventListener('click', () => {
  if (client.activeChat && confirm('Clear local message history for this conversation?')) {
    client.clearChatHistory(client.activeChat);
  }
});
$('btnRemoveFriend').addEventListener('click', () => {
  if (client.activeChat && confirm('Remove this paired device from your list?')) {
    client.removeFriend(client.activeChat);
  }
});

function exitSelectMode(rerender = true) {
  selectMode = false;
  selectedMsgIds.clear();
  if (rerender) scheduleRender();
}

function renderForwardTargets() {
  const q = $('fwdSearch').value.trim().toLowerCase();
  const entries = Object.entries(client.friends).filter(([id, name]) => {
    if (!q) return true;
    const num = (client.numbers[id] || '').toLowerCase();
    return name.toLowerCase().includes(q) || num.includes(q);
  });
  if (entries.length === 0) {
    $('fwdTargets').innerHTML = `<div style="padding:14px;text-align:center;color:var(--muted);font-size:12.5px">No matching devices</div>`;
  } else {
    $('fwdTargets').innerHTML = entries.map(([id, name]) => {
      const checked = forwardDraft.targets.has(id) ? 'checked' : '';
      const status = client.net.live.has(id)
        ? 'Direct P2P'
        : client.net.isRelayed(id)
          ? 'Encrypted Relay'
          : (client.numbers[id] ? `ID ${client.numbers[id]}` : '');
      return `
        <label class="fwd-target-row">
          <input type="checkbox" data-fwd-target="${escapeAttr(id)}" ${checked} />
          <div class="avatar" style="width:32px;height:32px;font-size:13px">${escapeHtml((name || '?').slice(0, 1))}</div>
          <div class="contact-meta">
            <div class="contact-name" style="font-size:13.5px">${escapeHtml(name)}</div>
            <div class="contact-sub" style="font-size:11.5px">${escapeHtml(status)}</div>
          </div>
        </label>
      `;
    }).join('');
  }
  const n = forwardDraft.targets.size;
  $('btnConfirmForward').disabled = n === 0;
  $('btnConfirmForward').textContent = n > 0 ? `Send (${n})` : 'Send';
}

function openForwardModal(msgs, { merged = false } = {}) {
  if (!msgs || msgs.length === 0) {
    showToast('Select at least one message');
    return;
  }
  if (Object.keys(client.friends).length === 0) {
    showToast('No paired devices available');
    return;
  }
  forwardDraft = { msgs, merged, targets: new Set() };
  $('fwdTitle').textContent = merged && msgs.length > 1
    ? `Forward Merged (${msgs.length} items)`
    : msgs.length > 1
      ? `Forward One-by-One (${msgs.length} items)`
      : 'Forward Message';
  $('fwdSearch').value = '';
  $('fwdComment').value = '';

  const previewEl = $('fwdPreview');
  if (msgs.length === 1) {
    const m = msgs[0];
    if (m.kind === 'text') {
      previewEl.innerHTML = `<div style="white-space:pre-wrap">${escapeHtml(m.body.slice(0, 180))}${m.body.length > 180 ? '…' : ''}</div>`;
    } else if (m.kind === 'image' && m.body) {
      previewEl.innerHTML = `<img src="data:image/jpeg;base64,${m.body}" alt="Preview" />`;
    } else if (isAttachment(m)) {
      previewEl.innerHTML = `<div><strong>📎 ${escapeHtml(m.body)}</strong><div style="font-size:12px;color:var(--muted);margin-top:2px">${formatBytes(m.size)}</div></div>`;
    } else {
      previewEl.textContent = `[Voice message ${m.seconds || 1}s]`;
    }
  } else {
    const lines = msgs.slice(0, 4).map((m) => {
      const p = m.kind === 'text' ? m.body.slice(0, 40) : m.kind === 'image' ? '[Image]' : isAttachment(m) ? `[File] ${m.body}` : '[Voice]';
      return `<div>• ${escapeHtml(p)}</div>`;
    });
    if (msgs.length > 4) lines.push(`<div style="color:var(--muted)">… ${msgs.length} items total</div>`);
    previewEl.innerHTML = lines.join('');
  }

  renderForwardTargets();
  openModal('modalForward');
}

$('fwdSearch').addEventListener('input', renderForwardTargets);
$('fwdTargets').addEventListener('change', (e) => {
  const cb = e.target.closest('[data-fwd-target]');
  if (!cb) return;
  const id = cb.dataset.fwdTarget;
  if (cb.checked) forwardDraft.targets.add(id);
  else forwardDraft.targets.delete(id);
  renderForwardTargets();
});

$('btnConfirmForward').addEventListener('click', async () => {
  const btn = $('btnConfirmForward');
  btn.disabled = true;
  btn.textContent = 'Forwarding…';
  try {
    const targets = [...forwardDraft.targets];
    const { sent, skipped } = await client.forwardMessages(targets, forwardDraft.msgs, {
      merged: forwardDraft.merged,
      comment: $('fwdComment').value,
    });
    closeModal('modalForward');
    if (selectMode) exitSelectMode();
    if (skipped.length > 0) {
      showToast(`Forwarded ${sent}, skipped ${skipped.length} (${skipped[0]})`);
    } else {
      showToast(`Forwarded to ${targets.length} device(s)`);
    }
  } catch (err) {
    showToast(err.message || 'Forward failed');
  } finally {
    btn.disabled = false;
    renderForwardTargets();
  }
});

$('btnSelectCancel').addEventListener('click', () => exitSelectMode());
$('btnSelectFwdSingle').addEventListener('click', () => {
  const list = client.history(client.activeChat).filter((m) => selectedMsgIds.has(m.id));
  openForwardModal(list, { merged: false });
});
$('btnSelectFwdMerged').addEventListener('click', () => {
  const list = client.history(client.activeChat).filter((m) => selectedMsgIds.has(m.id));
  openForwardModal(list, { merged: true });
});

// Messages delegation
$('messagesList').addEventListener('change', (e) => {
  const cb = e.target.closest('[data-toggle-select]');
  if (!cb) return;
  const id = cb.dataset.toggleSelect;
  if (cb.checked) selectedMsgIds.add(id);
  else selectedMsgIds.delete(id);
  scheduleRender();
});

$('messagesList').addEventListener('click', async (e) => {
  const fwdBtn = e.target.closest('[data-forward-msg]');
  if (fwdBtn) {
    const m = client.items.find((x) => x.id === fwdBtn.dataset.forwardMsg);
    if (m) openForwardModal([m], { merged: false });
    return;
  }
  const selBtn = e.target.closest('[data-select-msg]');
  if (selBtn) {
    selectMode = true;
    selectedMsgIds.clear();
    selectedMsgIds.add(selBtn.dataset.selectMsg);
    scheduleRender();
    return;
  }
  const copyBtn = e.target.closest('[data-copy-msg]');
  if (copyBtn) {
    const m = client.items.find((x) => x.id === copyBtn.dataset.copyMsg);
    if (m) {
      await navigator.clipboard.writeText(m.body);
      showToast('Copied to clipboard');
    }
    return;
  }
  const imgBtn = e.target.closest('[data-dl-img]') || e.target.closest('[data-open-img]');
  if (imgBtn) {
    const mid = imgBtn.dataset.dlImg || imgBtn.dataset.openImg;
    const m = client.items.find((x) => x.id === mid);
    if (m && m.body) {
      triggerBrowserDownload(`data:image/jpeg;base64,${m.body}`, `SpanSend-${m.id.slice(0, 8)}.jpg`);
    }
    return;
  }
  const dlBtn = e.target.closest('[data-dl-file]');
  if (dlBtn) {
    const m = client.items.find((x) => x.id === dlBtn.dataset.dlFile);
    if (m) client.transfers.toggleDownload(m, { forcePicker: false });
    return;
  }
  const pickBtn = e.target.closest('[data-dl-pick]');
  if (pickBtn) {
    const m = client.items.find((x) => x.id === pickBtn.dataset.dlPick);
    if (m) client.transfers.toggleDownload(m, { forcePicker: true });
  }
});

// Send text
function doSendText() {
  if (!client.activeChat) return;
  const input = $('msgInput');
  const val = input.value;
  if (!val.trim()) return;
  try {
    client.sendText(client.activeChat, val);
    input.value = '';
  } catch (err) {
    showToast(err.message || 'Send failed');
  }
}
$('btnSendText').addEventListener('click', doSendText);
$('msgInput').addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && !e.shiftKey && !isMobileViewport()) {
    e.preventDefault();
    doSendText();
  }
});

// Send files (batch queue)
let fileQueue = Promise.resolve();
function enqueueFilesToSend(files, { asImage = false } = {}) {
  const peerId = client.activeChat;
  if (!peerId || !client.friends[peerId]) {
    showToast('Select a paired device first');
    return;
  }
  for (const file of Array.from(files)) {
    fileQueue = fileQueue.then(async () => {
      try {
        if (asImage && file.type.startsWith('image/')) {
          $('hashStatus').textContent = `Compressing ${file.name}…`;
          await client.sendImageFile(peerId, file);
        } else {
          $('hashStatus').textContent = `Hashing ${file.name} (0%)`;
          await client.transfers.prepareAndSend(peerId, file, (done, total) => {
            const pct = total > 0 ? Math.floor((done / total) * 100) : 100;
            $('hashStatus').textContent = `Preparing ${file.name} (${pct}%)`;
          });
        }
      } catch (err) {
        showToast(err.message || `Failed to send ${file.name}`);
      } finally {
        $('hashStatus').textContent = '';
      }
    });
  }
}

$('btnSendFile').addEventListener('click', () => $('fileInput').click());
$('btnSendImage').addEventListener('click', () => $('imageInput').click());
$('fileInput').addEventListener('change', (e) => {
  if (e.target.files?.length) enqueueFilesToSend(e.target.files, { asImage: false });
  e.target.value = '';
});
$('imageInput').addEventListener('change', (e) => {
  if (e.target.files?.length) enqueueFilesToSend(e.target.files, { asImage: true });
  e.target.value = '';
});

// Drag & Drop files anywhere on chat pane
let dragDepth = 0;
const chatPane = $('chatPane');
chatPane.addEventListener('dragenter', (e) => {
  if (!client.activeChat) return;
  e.preventDefault();
  dragDepth++;
  $('dropOverlay').classList.remove('hidden');
});
chatPane.addEventListener('dragover', (e) => {
  if (!client.activeChat) return;
  e.preventDefault();
});
chatPane.addEventListener('dragleave', (e) => {
  if (!client.activeChat) return;
  dragDepth = Math.max(0, dragDepth - 1);
  if (dragDepth === 0) $('dropOverlay').classList.add('hidden');
});
chatPane.addEventListener('drop', (e) => {
  if (!client.activeChat) return;
  e.preventDefault();
  dragDepth = 0;
  $('dropOverlay').classList.add('hidden');
  if (e.dataTransfer?.files?.length) {
    enqueueFilesToSend(e.dataTransfer.files, { asImage: false });
  }
});

// Clipboard paste images or files
window.addEventListener('paste', (e) => {
  if (!client.activeChat) return;
  const items = e.clipboardData?.items;
  if (!items) return;
  const files = [];
  for (const it of items) {
    if (it.kind === 'file') {
      const f = it.getAsFile();
      if (f) files.push(f);
    }
  }
  if (files.length > 0) {
    e.preventDefault();
    const allImgs = files.every((f) => f.type.startsWith('image/') && f.size <= 5 * 1024 * 1024);
    enqueueFilesToSend(files, { asImage: allImgs });
  }
});

// PWA Service Worker & Install Prompt
if ('serviceWorker' in navigator && (location.protocol === 'https:' || location.hostname === 'localhost' || location.hostname === '127.0.0.1')) {
  navigator.serviceWorker.register('./sw.js', { updateViaCache: 'none' }).catch(() => {});
}

let deferredInstall = null;
window.addEventListener('beforeinstallprompt', (e) => {
  e.preventDefault();
  deferredInstall = e;
  $('btnInstallPwa').classList.remove('hidden');
});
$('btnInstallPwa').addEventListener('click', async () => {
  if (!deferredInstall) return;
  deferredInstall.prompt();
  await deferredInstall.userChoice;
  deferredInstall = null;
  $('btnInstallPwa').classList.add('hidden');
});

window.addEventListener('resize', syncMobileView);

// Start client
client.init();
if (location.hash === '#pro') {
  openProModal();
}
