// 1211远程 · 管理后台前端（无框架，原生 fetch）
// 鉴权：复用 /api/v1/auth/login，token 放 sessionStorage
(() => {
  'use strict';

  const $ = (sel) => document.querySelector(sel);
  const TOKEN_KEY = 'lanrc.admin.token';
  const ME_KEY = 'lanrc.admin.me';

  const state = { token: '', me: null, view: 'overview', data: {}, timer: null };

  // ---------------------------------------------------------------- 工具

  const esc = (v) =>
    String(v == null ? '' : v).replace(/[&<>"']/g, (c) => ({
      '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
    }[c]));

  const fmtTime = (iso) => {
    if (!iso) return '—';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return '—';
    const p = (n) => String(n).padStart(2, '0');
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
  };

  const ago = (iso) => {
    if (!iso) return '—';
    const ms = Date.now() - new Date(iso).getTime();
    if (ms < 0) return '刚刚';
    const s = Math.floor(ms / 1000);
    if (s < 60) return `${s} 秒前`;
    if (s < 3600) return `${Math.floor(s / 60)} 分钟前`;
    if (s < 86400) return `${Math.floor(s / 3600)} 小时前`;
    return `${Math.floor(s / 86400)} 天前`;
  };

  let toastTimer = null;
  function toast(msg, kind = '') {
    const el = $('#toast');
    el.textContent = msg;
    el.className = 'toast show ' + kind;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { el.className = 'toast ' + kind; }, 2600);
  }

  function openModal(html) {
    $('#modalBox').innerHTML = html;
    $('#modal').classList.remove('hidden');
  }
  function closeModal() {
    $('#modal').classList.add('hidden');
    $('#modalBox').innerHTML = '';
  }
  $('#modal').addEventListener('click', (e) => { if (e.target.id === 'modal') closeModal(); });

  // ---------------------------------------------------------------- 请求

  async function api(path, { method = 'GET', body } = {}) {
    const headers = { Authorization: `Bearer ${state.token}` };
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    const resp = await fetch(path, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    let json = null;
    try { json = await resp.json(); } catch { /* 空体 */ }
    if (resp.status === 401) {
      signOut(true);
      throw new Error('登录已过期，请重新登录');
    }
    if (!resp.ok || !json || json.ok === false) {
      const msg = (json && json.error && json.error.message) || `请求失败 HTTP ${resp.status}`;
      throw new Error(msg);
    }
    return json.data;
  }

  // ---------------------------------------------------------------- 登录

  async function signIn(username, password) {
    const resp = await fetch('/api/v1/auth/login', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ username, password }),
    });
    const json = await resp.json().catch(() => null);
    if (!resp.ok || !json || json.ok === false) {
      throw new Error((json && json.error && json.error.message) || '用户名或密码错误');
    }
    const { token, user } = json.data;
    if (!user || user.role !== 'admin') {
      throw new Error('该账号不是管理员，无法进入管理后台');
    }
    state.token = token;
    state.me = user;
    sessionStorage.setItem(TOKEN_KEY, token);
    sessionStorage.setItem(ME_KEY, JSON.stringify(user));
  }

  function signOut(silent) {
    state.token = '';
    state.me = null;
    sessionStorage.removeItem(TOKEN_KEY);
    sessionStorage.removeItem(ME_KEY);
    if (state.timer) { clearInterval(state.timer); state.timer = null; }
    $('#app').classList.add('hidden');
    $('#login').classList.remove('hidden');
    if (silent) $('#loginHint').textContent = '登录已过期，请重新登录';
    else $('#loginHint').textContent = '仅管理员账号可进入本控制台';
    $('#loginHint').classList.remove('err');
  }

  $('#loginForm').addEventListener('submit', async (e) => {
    e.preventDefault();
    const btn = $('#loginBtn');
    const hint = $('#loginHint');
    btn.disabled = true;
    hint.textContent = '正在登录…';
    hint.classList.remove('err');
    try {
      await signIn($('#username').value.trim(), $('#password').value);
      hint.textContent = '';
      $('#password').value = '';
      enterApp();
    } catch (err) {
      hint.textContent = err.message;
      hint.classList.add('err');
    } finally {
      btn.disabled = false;
    }
  });

  $('#logout').addEventListener('click', (e) => { e.preventDefault(); signOut(false); });

  function enterApp() {
    $('#login').classList.add('hidden');
    $('#app').classList.remove('hidden');
    $('#whoami').textContent = state.me ? (state.me.displayName || state.me.username) : '';
    const hashView = (location.hash || '').replace('#', '');
    navTo(['overview', 'devices', 'ota', 'users', 'sessions', 'settings'].includes(hashView) ? hashView : 'overview');
    if (state.timer) clearInterval(state.timer);
    // 在线状态靠心跳，30s 刷一次就够
    state.timer = setInterval(() => {
      if (state.view === 'overview' || state.view === 'devices' || state.view === 'ota') render(state.view, true).catch(() => {});
    }, 30000);
  }

  // ---------------------------------------------------------------- 导航

  const TITLES = { overview: '概览', devices: '设备', ota: '升级', users: '账号', sessions: '会话', settings: '设置' };

  function navTo(view) {
    state.view = view;
    $('#pageTitle').textContent = TITLES[view] || '';
    document.querySelectorAll('#nav a').forEach((a) => {
      a.classList.toggle('active', a.dataset.view === view);
    });
    location.hash = view;
    render(view).catch((err) => toast(err.message, 'err'));
  }

  document.querySelectorAll('#nav a').forEach((a) => {
    a.addEventListener('click', (e) => { e.preventDefault(); navTo(a.dataset.view); });
  });

  $('#refreshBtn').addEventListener('click', () => {
    render(state.view).then(() => toast('已刷新', 'ok')).catch((err) => toast(err.message, 'err'));
  });

  // ---------------------------------------------------------------- 视图

  async function render(view, quiet) {
    const box = $('#view');
    if (!quiet) box.innerHTML = '<div class="empty">加载中…</div>';
    if (view === 'overview') return renderOverview(box);
    if (view === 'devices') return renderDevices(box);
    if (view === 'ota') return renderOta(box);
    if (view === 'users') return renderUsers(box);
    if (view === 'sessions') return renderSessions(box);
    if (view === 'settings') return renderSettings(box);
  }

  async function renderOverview(box) {
    const d = await api('/api/v1/admin/overview');
    state.data.overview = d;
    const onlinePct = d.devices ? Math.round((d.online / d.devices) * 100) : 0;
    box.innerHTML = `
      <div class="cards">
        <div class="card"><div class="k">在线设备</div><div class="v">${d.online}<small>/ ${d.devices} 台</small></div></div>
        <div class="card"><div class="k">账号数</div><div class="v">${d.users}<small>${d.disabledUsers ? '停用 ' + d.disabledUsers : '全部可用'}</small></div></div>
        <div class="card"><div class="k">在线率</div><div class="v">${onlinePct}<small>%</small></div></div>
        <div class="card"><div class="k">近 24h 会话</div><div class="v">${d.sessions24}<small>次</small></div></div>
        <div class="card"><div class="k">已配免密</div><div class="v">${d.devicesWithPassword}<small>台</small></div></div>
        <div class="card"><div class="k">服务运行</div><div class="v">${fmtUptime(d.uptimeSec)}</div></div>
      </div>
      <div class="panel">
        <div class="panel-head">
          <h3>系统信息</h3>
          <span class="sub">v${esc(d.version)}</span>
        </div>
        <table>
          <tbody>
            <tr><th style="width:160px">服务名</th><td class="mono">${esc(d.service)}</td></tr>
            <tr><th>服务器时间</th><td>${fmtTime(d.serverTime)}</td></tr>
            <tr><th>统一免密密码</th><td>${d.defaultAbPassword ? '<span class="tag member">已设置</span>' : '<span class="tag">未设置</span>'}</td></tr>
          </tbody>
        </table>
      </div>`;
  }

  function fmtUptime(sec) {
    const s = Number(sec || 0);
    if (s < 60) return `${s}s`;
    if (s < 3600) return `${Math.floor(s / 60)}m`;
    if (s < 86400) return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`;
    return `${Math.floor(s / 86400)}d ${Math.floor((s % 86400) / 3600)}h`;
  }

  async function renderDevices(box) {
    const d = await api('/api/v1/admin/devices');
    state.data.devices = d.devices;
    const rows = d.devices.map((x) => `
      <tr>
        <td>
          <div>${esc(x.alias || x.name || '设备 ' + x.peerId)}</div>
          <div class="mono" style="font-size:11px">${esc(x.name && x.alias ? x.name : '')}</div>
        </td>
        <td class="mono">${esc(x.peerId)}</td>
        <td>${esc(x.owner.username)}</td>
        <td>${esc(x.os || '—')}</td>
        <td><span class="dot ${x.online ? 'on' : 'off'}">${x.online ? '在线' : ago(x.lastSeen)}</span></td>
        <td>${x.hasPassword ? '<span class="tag member">已配</span>' : '<span class="tag">继承</span>'}</td>
        <td>${esc(x.group || '—')}</td>
        <td class="ops">
          <button class="ghost sm" data-edit="${esc(x.id)}">编辑</button>
          <button class="danger sm" data-del="${esc(x.id)}">删除</button>
        </td>
      </tr>`).join('');

    box.innerHTML = `
      <div class="panel" style="margin-top:0">
        <div class="panel-head">
          <h3>全部设备</h3>
          <span class="sub">共 ${d.devices.length} 台，在线 ${d.devices.filter((x) => x.online).length} 台</span>
        </div>
        ${d.devices.length ? `<table>
          <thead><tr><th>名称</th><th>设备 ID</th><th>所属账号</th><th>系统</th><th>状态</th><th>免密</th><th>分组</th><th style="width:130px">操作</th></tr></thead>
          <tbody>${rows}</tbody>
        </table>` : '<div class="empty">还没有设备登录过。同事用客户端登录一次，这里就会自动出现。</div>'}
      </div>`;

    box.querySelectorAll('[data-edit]').forEach((b) => {
      b.addEventListener('click', () => editDevice(b.dataset.edit));
    });
    box.querySelectorAll('[data-del]').forEach((b) => {
      b.addEventListener('click', () => removeDevice(b.dataset.del));
    });
  }

  function editDevice(id) {
    const dev = (state.data.devices || []).find((x) => x.id === id);
    if (!dev) return;
    openModal(`
      <h3>编辑设备</h3>
      <p class="modal-sub">${esc(dev.peerId)} · ${esc(dev.owner.username)}</p>
      <label>显示名称<input id="dAlias" value="${esc(dev.alias || '')}" placeholder="留空则显示主机名 ${esc(dev.name || '')}"></label>
      <label>分组<input id="dGroup" value="${esc(dev.group || '')}" placeholder="如 财务部"></label>
      <label>备注<input id="dNote" value="${esc(dev.note || '')}"></label>
      <label>免密密码<input id="dPw" value="" placeholder="${dev.hasPassword ? '已设置，留空则不修改' : '留空则使用统一密码'}"></label>
      <label style="display:flex;align-items:center;gap:8px">
        <input type="checkbox" id="dAllow" ${dev.allowUnattended ? 'checked' : ''} style="width:auto;margin:0">
        允许无人值守访问
      </label>
      <div class="row">
        <button class="ghost" id="mCancel">取消</button>
        <button id="mSave">保存</button>
      </div>`);
    $('#mCancel').addEventListener('click', closeModal);
    $('#mSave').addEventListener('click', async () => {
      const body = {
        alias: $('#dAlias').value.trim(),
        group: $('#dGroup').value.trim(),
        note: $('#dNote').value.trim(),
        allowUnattended: $('#dAllow').checked,
      };
      const pw = $('#dPw').value;
      if (pw) body.password = pw;
      try {
        await api(`/api/v1/admin/devices/${encodeURIComponent(id)}`, { method: 'PATCH', body });
        closeModal();
        toast('已保存', 'ok');
        render('devices');
      } catch (err) { toast(err.message, 'err'); }
    });
  }

  async function removeDevice(id) {
    const dev = (state.data.devices || []).find((x) => x.id === id);
    if (!confirm(`确定解绑设备「${dev ? (dev.alias || dev.name || dev.peerId) : id}」？\n该设备会从账号的设备列表里消失，被控端本身不受影响。`)) return;
    try {
      await api(`/api/v1/admin/devices/${encodeURIComponent(id)}`, { method: 'DELETE' });
      toast('已解绑', 'ok');
      render('devices');
    } catch (err) { toast(err.message, 'err'); }
  }

  // ---------------------------------------------------------------- OTA 升级

  // OTA 端点挂载在 Pro API 兼容层（/api/ota/*），返回体不带 {ok,data} 包装：
  // 成功直接是数据本身，失败是 {error: "..."}。
  async function otaApi(path, opts = {}) {
    const headers = Object.assign({ Authorization: `Bearer ${state.token}` }, opts.headers || {});
    const resp = await fetch(path, Object.assign({}, opts, { headers }));
    let json = null;
    try { json = await resp.json(); } catch { /* 空体 */ }
    if (resp.status === 401) {
      signOut(true);
      throw new Error('登录已过期，请重新登录');
    }
    if (!resp.ok || !json || json.error) {
      throw new Error((json && json.error) || `请求失败 HTTP ${resp.status}`);
    }
    return json;
  }

  const fmtSize = (n) => {
    const v = Number(n || 0);
    if (v < 1024) return `${v} B`;
    if (v < 1048576) return `${(v / 1024).toFixed(0)} KB`;
    return `${(v / 1048576).toFixed(1)} MB`;
  };

  const OTA_STATUS = {
    downloading: { text: '下载中', cls: 'member' },
    applying: { text: '升级中', cls: 'member' },
    success: { text: '已升级', cls: 'admin' },
    failed: { text: '失败', cls: 'off' },
  };

  async function renderOta(box) {
    const [relRes, stRes] = await Promise.all([
      otaApi('/api/ota/releases'),
      otaApi('/api/ota/status'),
    ]);
    const releases = relRes.data || [];
    const statuses = stRes.data || [];
    const active = releases.find((x) => x.active);
    state.data.ota = { releases };

    const relRows = releases.map((x) => `
      <tr>
        <td><strong>${esc(x.version)}</strong>${x.active ? ' <span class="tag admin">当前推送</span>' : ''}${x.force ? ' <span class="tag off">强制</span>' : ''}</td>
        <td class="num">${fmtSize(x.size)}</td>
        <td>${fmtTime(new Date(x.createdAt).toISOString())}</td>
        <td>${esc(x.createdBy || '—')}</td>
        <td>${esc(x.notes || '—')}</td>
        <td class="ops"><button class="danger sm" data-ota-del="${esc(x.id)}">删除</button></td>
      </tr>`).join('');

    const stRows = statuses.map((x) => {
      const m = OTA_STATUS[x.status] || { text: x.status || '—', cls: '' };
      return `
      <tr>
        <td>${esc(x.name || '—')}<div class="mono" style="font-size:11px">${esc(x.peerId)}</div></td>
        <td>${esc(x.version || '—')}</td>
        <td>${esc(x.targetVersion || '—')}</td>
        <td><span class="tag ${m.cls}">${esc(m.text)}</span></td>
        <td>${esc(x.message || '—')}</td>
        <td>${ago(new Date(x.updatedAt).toISOString())}</td>
      </tr>`;
    }).join('');

    box.innerHTML = `
      <div class="panel" style="margin-top:0">
        <div class="panel-head">
          <h3>发布新版本</h3>
          <span class="sub">${active ? '当前推送：' + esc(active.version) : '当前没有推送中的版本'}</span>
        </div>
        <div style="padding:18px">
          <p class="sub" style="margin:0 0 14px;font-size:12px;color:var(--text-3)">
            上传新版客户端整包（zip，打包「2-客户端/app」目录内容，含 1211Remote.exe）。
            发布后，登录本服务器的客户端会在下一次心跳发现新版本，自动下载、校验、替换并重启，
            无需逐台操作。<strong>版本号必须高于客户端当前版本才会触发升级</strong>（如 1.5.7 → 1.5.8）。
          </p>
          <div style="display:flex;gap:12px;flex-wrap:wrap;align-items:flex-end">
            <label style="flex:0 0 140px;font-size:12px;color:var(--text-2)">版本号
              <input id="otaVer" placeholder="例如 1.5.6（需手动输入）">
            </label>
            <label style="flex:1 1 260px;font-size:12px;color:var(--text-2)">更新说明
              <input id="otaNotes" placeholder="本次更新内容（会显示在客户端，可不填）">
            </label>
            <label style="flex:0 0 auto;display:flex;align-items:center;gap:6px;font-size:12px;color:var(--text-2);padding-bottom:8px">
              <input type="checkbox" id="otaForce" style="width:auto;margin:0"> 强制升级（忽略会话占用）
            </label>
          </div>
          <div style="display:flex;gap:12px;align-items:center;margin-top:14px">
            <input type="file" id="otaFile" accept=".zip" style="max-width:340px">
            <button id="otaPublish">发布并推送</button>
            <span id="otaUpState" class="sub" style="font-size:12px"></span>
          </div>
        </div>
      </div>
      <div class="panel">
        <div class="panel-head"><h3>版本记录</h3><span class="sub">共 ${releases.length} 个</span></div>
        ${releases.length ? `<table>
          <thead><tr><th>版本</th><th>大小</th><th>发布时间</th><th>发布人</th><th>更新说明</th><th style="width:90px">操作</th></tr></thead>
          <tbody>${relRows}</tbody>
        </table>` : '<div class="empty">还没有发布过升级包。<br><span style="font-size:12px">用上面的表单上传一个即可。</span></div>'}
      </div>
      <div class="panel">
        <div class="panel-head"><h3>设备升级状态</h3><span class="sub">共 ${statuses.length} 台有记录</span></div>
        ${statuses.length ? `<table>
          <thead><tr><th>设备</th><th>升级前版本</th><th>目标版本</th><th>状态</th><th>说明</th><th>更新时间</th></tr></thead>
          <tbody>${stRows}</tbody>
        </table>` : '<div class="empty">还没有设备上报过升级状态。</div>'}
      </div>`;

    const btn = $('#otaPublish');
    btn.addEventListener('click', async () => {
      const file = $('#otaFile').files && $('#otaFile').files[0];
      const version = $('#otaVer').value.trim().replace(/^v/i, '');
      const notes = $('#otaNotes').value.trim();
      const force = $('#otaForce').checked ? '1' : '0';
      const stateEl = $('#otaUpState');
      if (!file) return toast('请先选择升级包 zip', 'err');
      if (!version) return toast('请先填写版本号（输入框里的灰字只是示例，例如 1.5.6）', 'err');
      if (!/^\d+(\.\d+){1,3}$/.test(version)) return toast('版本号格式应为 1.5.6 这种形式', 'err');
      btn.disabled = true;
      stateEl.textContent = '上传中 0%';
      // 用 XHR 才能看到上传进度（30MB 左右的包在内网也就几秒）
      try {
        const data = await new Promise((resolve, reject) => {
          const xhr = new XMLHttpRequest();
          xhr.open('POST', `/api/ota/publish?version=${encodeURIComponent(version)}&notes=${encodeURIComponent(notes)}&force=${force}`);
          xhr.setRequestHeader('Authorization', `Bearer ${state.token}`);
          xhr.setRequestHeader('Content-Type', 'application/zip');
          xhr.upload.onprogress = (e) => {
            if (e.lengthComputable) stateEl.textContent = `上传中 ${Math.round((e.loaded / e.total) * 100)}%`;
          };
          xhr.onload = () => {
            let json = null;
            try { json = JSON.parse(xhr.responseText); } catch { /* ignore */ }
            if (xhr.status >= 200 && xhr.status < 300 && json && !json.error) resolve(json);
            else if (xhr.status === 401) { signOut(true); reject(new Error('登录已过期，请重新登录')); }
            else reject(new Error((json && json.error) || `上传失败 HTTP ${xhr.status}`));
          };
          xhr.onerror = () => reject(new Error('上传失败：网络错误'));
          xhr.send(file);
        });
        stateEl.textContent = '';
        toast(`已发布 ${data.version}，客户端将自动升级`, 'ok');
        render('ota');
      } catch (err) {
        stateEl.textContent = '';
        toast(err.message, 'err');
      } finally {
        btn.disabled = false;
      }
    });

    box.querySelectorAll('[data-ota-del]').forEach((b) => {
      b.addEventListener('click', async () => {
        const rel = releases.find((x) => x.id === b.dataset.otaDel);
        if (!rel) return;
        if (!confirm(`删除版本 ${rel.version}？\n${rel.active ? '这是当前推送中的版本，删除后未升级的客户端将不再收到推送。' : '仅从历史记录中移除。'}`)) return;
        try {
          await otaApi(`/api/ota/releases/${encodeURIComponent(rel.id)}`, { method: 'DELETE' });
          toast('已删除', 'ok');
          render('ota');
        } catch (err) { toast(err.message, 'err'); }
      });
    });
  }

  async function renderUsers(box) {
    const d = await api('/api/v1/admin/users');
    state.data.users = d.users;
    const rows = d.users.map((u) => `
      <tr>
        <td>
          <div>${esc(u.displayName || u.username)}${u.id === (state.me && state.me.id) ? ' <span class="tag">当前</span>' : ''}</div>
          <div class="mono" style="font-size:11px">${esc(u.username)}</div>
        </td>
        <td><span class="tag ${u.role}">${u.role === 'admin' ? '管理员' : '成员'}</span></td>
        <td>${u.disabled ? '<span class="tag off">已停用</span>' : '<span class="dot on">正常</span>'}</td>
        <td class="num">${u.deviceCount}<span style="color:var(--text-3)"> / ${u.onlineCount}</span></td>
        <td>${u.lastActive ? ago(u.lastActive) : '—'}</td>
        <td class="ops">
          <button class="ghost sm" data-pw="${esc(u.id)}">改密</button>
          <button class="ghost sm" data-toggle="${esc(u.id)}">${u.disabled ? '启用' : '停用'}</button>
          <button class="danger sm" data-del="${esc(u.id)}">删除</button>
        </td>
      </tr>`).join('');

    box.innerHTML = `
      <div class="panel" style="margin-top:0">
        <div class="panel-head">
          <h3>账号</h3>
          <div style="display:flex;gap:10px;align-items:center">
            <span class="sub">共 ${d.users.length} 个</span>
            <button class="sm" id="addUser">新建账号</button>
          </div>
        </div>
        <table>
          <thead><tr><th>账号</th><th>角色</th><th>状态</th><th>设备（在线）</th><th>最后活跃</th><th style="width:200px">操作</th></tr></thead>
          <tbody>${rows}</tbody>
        </table>
      </div>
      <div class="panel">
        <div class="panel-head"><h3>说明</h3></div>
        <table><tbody>
          <tr><th style="width:160px">账号的作用</th><td>决定「设备列表里能看到谁」。同一账号多台机器可同时登录，设备互通。</td></tr>
          <tr><th>隔离开关</th><td>不同账号互相看不到对方的设备，跨账号访问返回 404。</td></tr>
          <tr><th>与连接的关系</th><td>账号只管列表可见性；真正的连接鉴权仍由 hbbs 的 ID + 设备密码决定。</td></tr>
        </tbody></table>
      </div>`;

    $('#addUser').addEventListener('click', () => userModal(null));
    box.querySelectorAll('[data-pw]').forEach((b) => b.addEventListener('click', () => userModal(b.dataset.pw)));
    box.querySelectorAll('[data-toggle]').forEach((b) => {
      b.addEventListener('click', async () => {
        const u = state.data.users.find((x) => x.id === b.dataset.toggle);
        try {
          await api(`/api/v1/admin/users/${encodeURIComponent(u.id)}`, { method: 'PATCH', body: { disabled: !u.disabled } });
          toast(u.disabled ? '已启用' : '已停用', 'ok');
          render('users');
        } catch (err) { toast(err.message, 'err'); }
      });
    });
    box.querySelectorAll('[data-del]').forEach((b) => {
      b.addEventListener('click', async () => {
        const u = state.data.users.find((x) => x.id === b.dataset.del);
        if (!confirm(`删除账号「${u.username}」？\n它名下的 ${u.deviceCount} 台设备记录会一并删除（被控端机器不受影响）。此操作不可撤销。`)) return;
        try {
          await api(`/api/v1/admin/users/${encodeURIComponent(u.id)}`, { method: 'DELETE' });
          toast('已删除', 'ok');
          render('users');
        } catch (err) { toast(err.message, 'err'); }
      });
    });
  }

  function userModal(id) {
    const user = id ? state.data.users.find((x) => x.id === id) : null;
    openModal(`
      <h3>${user ? '重置密码' : '新建账号'}</h3>
      <p class="modal-sub">${user ? esc(user.username) : '密码至少 8 位，创建后把账号密码发给同事'}</p>
      ${user ? '' : `
        <label>用户名<input id="uName" placeholder="zhangsan（字母数字 . _ -）"></label>
        <label>显示名<input id="uDisplay" placeholder="张三"></label>
        <label>角色
          <select id="uRole">
            <option value="member">成员（只看自己的设备）</option>
            <option value="admin">管理员（可进本后台）</option>
          </select>
        </label>`}
      <label>密码<input id="uPw" type="text" placeholder="至少 8 位"></label>
      <div class="row">
        <button class="ghost" id="mCancel">取消</button>
        <button id="mSave">${user ? '重置' : '创建'}</button>
      </div>`);
    $('#mCancel').addEventListener('click', closeModal);
    $('#mSave').addEventListener('click', async () => {
      const pw = $('#uPw').value.trim();
      if (pw.length < 8) return toast('密码至少 8 位', 'err');
      try {
        if (user) {
          await api(`/api/v1/admin/users/${encodeURIComponent(user.id)}`, { method: 'PATCH', body: { password: pw } });
          toast('密码已重置，该账号旧的登录状态已失效', 'ok');
        } else {
          await api('/api/v1/admin/users', {
            method: 'POST',
            body: {
              username: $('#uName').value.trim(),
              displayName: $('#uDisplay').value.trim(),
              role: $('#uRole').value,
              password: pw,
            },
          });
          toast('账号已创建', 'ok');
        }
        closeModal();
        render('users');
      } catch (err) { toast(err.message, 'err'); }
    });
  }

  async function renderSessions(box) {
    const d = await api('/api/v1/admin/sessions');
    const rows = d.sessions.map((s) => `
      <tr>
        <td>${fmtTime(s.startedAt)}</td>
        <td>${esc(s.owner || '—')}</td>
        <td class="mono">${esc(s.fromPeer || '—')} → ${esc(s.toPeer)}</td>
        <td>${s.endedAt ? fmtTime(s.endedAt) : '<span class="dot on">进行中</span>'}</td>
        <td>${esc(s.clientName || '—')}</td>
        <td class="mono">${esc(s.ip || '—')}</td>
      </tr>`).join('');
    box.innerHTML = `
      <div class="panel" style="margin-top:0">
        <div class="panel-head"><h3>最近 200 条会话</h3><span class="sub">共 ${d.sessions.length} 条</span></div>
        ${d.sessions.length ? `<table>
          <thead><tr><th>开始时间</th><th>账号</th><th>发起 → 目标</th><th>结束</th><th>客户端</th><th>来源 IP</th></tr></thead>
          <tbody>${rows}</tbody>
        </table>` : '<div class="empty">还没有会话记录。<br><span style="font-size:12px">只有客户端主动上报审计时才会记录，当前版本主要靠 hbbs 日志追溯。</span></div>'}
      </div>`;
  }

  async function renderSettings(box) {
    const d = await api('/api/v1/admin/settings');
    box.innerHTML = `
      <div class="panel" style="margin-top:0">
        <div class="panel-head"><h3>统一免密密码</h3></div>
        <div style="padding:18px">
          <p class="sub" style="margin:0 0 14px;font-size:12px;color:var(--text-3)">
            当设备没有单独设置密码时，客户端用这里的值免密连接。对应被控端的「无人值守密码」。
            留空表示不下发，客户端仍会弹密码框。
          </p>
          <label style="display:block;font-size:12px;color:var(--text-2)">
            密码
            <input id="sPw" value="${esc(d.defaultAbPassword)}" placeholder="留空 = 不下发">
          </label>
          <div style="margin-top:16px"><button id="sSave">保存</button></div>
        </div>
      </div>
      <div class="panel">
        <div class="panel-head"><h3>生效方式</h3></div>
        <table><tbody>
          <tr><th style="width:160px">什么时候生效</th><td>客户端下次拉取地址簿时（登录后或手动刷新列表）即拿到新密码。</td></tr>
          <tr><th>优先级</th><td>设备单独设置的密码 &gt; 这里的统一密码 &gt; 客户端弹框输入。</td></tr>
          <tr><th>安全提示</th><td>密码以明文存在本机 SQLite 中，仅限内网自有服务器使用。若要更高安全，请改用设备单独密码 + 定期轮换。</td></tr>
        </tbody></table>
      </div>`;
    $('#sSave').addEventListener('click', async () => {
      try {
        await api('/api/v1/admin/settings', { method: 'PATCH', body: { defaultAbPassword: $('#sPw').value } });
        toast('已保存', 'ok');
        render('settings');
      } catch (err) { toast(err.message, 'err'); }
    });
  }

  // ---------------------------------------------------------------- 启动

  function tickClock() {
    const now = new Date();
    const p = (n) => String(n).padStart(2, '0');
    $('#clock').textContent = `${p(now.getHours())}:${p(now.getMinutes())}:${p(now.getSeconds())}`;
  }
  tickClock();
  setInterval(tickClock, 1000);

  (async function boot() {
    const token = sessionStorage.getItem(TOKEN_KEY);
    const me = sessionStorage.getItem(ME_KEY);
    if (!token || !me) return;
    state.token = token;
    try { state.me = JSON.parse(me); } catch { return signOut(true); }
    try {
      const d = await api('/api/v1/auth/me');
      if (!d.user || d.user.role !== 'admin') return signOut(true);
      state.me = d.user;
      enterApp();
    } catch {
      signOut(true);
    }
  })();
})();
