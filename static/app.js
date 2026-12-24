(() => {
  "use strict";

  const I18N = window.LAB_I18N;
  const $ = id => document.getElementById(id);
  const stamp = ts => ts ? new Date(ts * 1000).toLocaleString(state.lang === "zh" ? "zh-CN" : "en-GB", {hour12:false}) : "—";

  const state = {
    lang: /^zh(?:-|$)/i.test(navigator.language) ? "zh" : "en",
    rangeHours: [6,24,168].find(h => h === +localStorage.getItem("range")) || 24,
    sort: localStorage.getItem("sort") === "rss_gb" ? "rss_gb" : "cores",
    stats: {},
    reqSeq: 0,
    histSeq: 0,
    lastData: null,
    lastHistory: [],
  };

  function t(key) {
    return (I18N[state.lang] && I18N[state.lang][key]) || I18N.en[key] || key;
  }

  function esc(str) {
    return String(str ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function fmtCores(n) {
    if (n === null || n === undefined || Number.isNaN(Number(n))) return "—";
    const num = Number(n);
    return Number.isInteger(num) ? String(num) : num.toFixed(1).replace(/\.0$/, "");
  }

  function fmtGb(gb) {
    if (gb === null || gb === undefined || Number.isNaN(Number(gb))) return "—";
    const n = Number(gb);
    if (n >= 1024) return `${(n / 1024).toFixed(1)} ${t("unitTb")}`;
    return `${n >= 100 ? Math.round(n) : n.toFixed(1).replace(/\.0$/, "")} ${t("unitGb")}`;
  }

  function fmtDuration(sec, compact = false) {
    const s = Math.max(0, Math.floor(Number(sec) || 0));
    const d = Math.floor(s / 86400);
    const h = Math.floor((s % 86400) / 3600);
    const m = Math.floor((s % 3600) / 60);
    if (state.lang === "zh") {
      if (compact) {
        if (d > 0) return d+"天"+h+"时";
        if (h > 0) return h+"时"+m+"分";
        return m > 0 ? m+"分" : s+"秒";
      }
      if (d > 0) return d+" 天 "+h+" 小时";
      if (h > 0) return h+" 小时 "+m+" 分";
      return m > 0 ? m+" 分" : s+" 秒";
    }
    if (d > 0) return `${d}d ${h}h`;
    if (h > 0) return `${h}h ${m}m`;
    if (m > 0) return `${m}m`;
    return `${s}s`;
  }

  function fmtAgo(sec) {
    if (sec === null || sec === undefined) return "—";
    const s = Math.max(0, Math.floor(sec));
    if (s < 5) return t("justNow");
    if (s < 60) return `${s}${t("agoSeconds")}`;
    if (s < 3600) return `${Math.floor(s / 60)}${t("agoMinutes")}`;
    return `${Math.floor(s / 3600)}${t("agoHours")}`;
  }

  function fmtClock(tsSec) {
    if (!tsSec) return "—";
    const d = new Date(tsSec * 1000);
    return d.toLocaleTimeString(state.lang === "zh" ? "zh-CN" : "en-US", {
      hour12: false,
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    });
  }

  function applyStaticI18n() {
    document.documentElement.lang = state.lang;
    document.title = t("pageTitle");
    document.querySelectorAll("[data-i18n]").forEach((el) => {
      const key = el.getAttribute("data-i18n");
      el.textContent = t(key);
    });
  }

  function renderStatus(data) {
    const age = Date.now()/1000 - (data?.received || data?.snapshot?.timestamp);
    const stale = data?.snapshot && (data.error || data.stale || age > 2*(data.interval_s || 60)+15);
    const key = data?.error ? "offline" : stale ? "stale" : data?.ok ? "online" : "connecting";
    $("live").dataset.state = key;
    $("live").textContent = t(key) + (stale && data.error ? " · "+t("stale") : "");
    document.body.classList.toggle("stale", Boolean(stale));
    $("timing").textContent = data ? `SSH ${data.probe_ms ?? "—"} ms · ${t("sample")} ${data.interval_s ?? "—"}s` : "";
    const bad = stale || data?.error;
    $("status-notice").className = bad ? "notice error" : "notice";
    $("status-notice").hidden = !bad && !data?.demo;
    $("notice-title").textContent = stale ? t("stale") + " · " + stamp(data.snapshot.timestamp) : bad ? t("offline") : t("demoNoticeTitle");
    $("notice-body").textContent = data?.error || (stale ? fmtAgo(age) : t("demoNoticeBody"));
  }

  function breakdown(id, entries) {
    $(id).innerHTML = entries.map(([label, value, segment]) => `
      <div><dt>${segment ? `<i class="swatch ${segment}"></i>` : ""}${esc(t(label))}</dt>
        <dd class="mono">${esc(value)}</dd></div>`).join("");
  }

  function renderOverview(snap) {
    const hostLabel = document.getElementById("host-label");
    hostLabel.textContent = `${snap.hostname} · ${snap.user}`;

    const today = new Date(snap.timestamp * 1000).toDateString() === new Date().toDateString();
    $("meta-updated").textContent = `${t("lastUpdated")} ${today ? fmtClock(snap.timestamp) : stamp(snap.timestamp)}`;
    $("meta-updated").title = stamp(snap.timestamp);
    document.getElementById("meta-load").textContent = `${t("loadAvg")} ${snap.load_avg.join(" / ")}`;
    document.getElementById("meta-uptime").textContent = `${t("uptime")} ${fmtDuration(snap.uptime_s)}`;

    // CPU
    const cpu = snap.cpu;
    const cpuUsed = cpu.mine_cores + cpu.others_cores;
    const cpuMinePct = Math.min(100, (cpu.mine_cores / cpu.total_cores) * 100);
    const cpuOthersPct = Math.min(100 - cpuMinePct, (cpu.others_cores / cpu.total_cores) * 100);
    document.getElementById("cpu-primary").innerHTML = `${fmtCores(cpuUsed)} <small>/ ${cpu.total_cores} ${t("unitCores")}</small>`;
    document.getElementById("cpu-seg-mine").style.width = `${cpuMinePct.toFixed(1)}%`;
    document.getElementById("cpu-seg-others").style.width = `${cpuOthersPct.toFixed(1)}%`;
    breakdown("cpu-legend", [
      ["mine", fmtCores(cpu.mine_cores), "mine"],
      ["others", fmtCores(cpu.others_cores), "others"],
      ["idle", fmtCores(cpu.idle_cores), "idle"],
    ]);
    $("cpu-total").textContent = (cpu.estimated ? t("estimate")+" " : "")+(cpu.busy_pct ?? fmtCores(cpuUsed*100/cpu.total_cores))+"%";
    $("wait").textContent = cpu.iowait_pct == null ? "—" : cpu.iowait_pct+"%";
    const mem = snap.memory;
    const used = mem.used_gb ?? (mem.total_gb - mem.free_gb);
    $("mem-total").textContent = fmtCores(100 * used / mem.total_gb) + "%";
    $("mem-primary").innerHTML = `${fmtGb(used)} <small>/ ${fmtGb(mem.total_gb)}</small>`;
    $("mem-seg-others").style.width = 100 * used / mem.total_gb + "%";
    breakdown("mem-legend", [
      ["available", fmtGb(mem.free_gb)], ["legendRSS", fmtGb(mem.mine_gb)]
    ]);
    $("swap").textContent = fmtGb(mem.swap_used) + " / " + fmtGb(mem.swap_total);
    document.querySelector("#card-disk .metric-label").textContent = t("diskTitle").replace("/home",snap.disk.mount);
    // Disk
    const disk = snap.disk;
    const diskCard = document.getElementById("card-disk");
    diskCard.classList.toggle("alert", Boolean(disk.alert));
    document.getElementById("disk-total").textContent = fmtGb(disk.total_gb);
    document.getElementById("disk-primary").innerHTML = `${fmtGb(disk.free_gb)} <small>${t("free")}</small>`;
    const diskBar = document.getElementById("disk-seg-used");
    diskBar.className = disk.alert ? "seg-danger" : "seg-others";
    diskBar.style.width = `${Math.min(100, disk.used_pct).toFixed(2)}%`;
    const change = h => {
      const n = disk.changes?.[h];
      if (n == null) return "—";
      return (n>0?"+":n<0?"−":"")+fmtCores(Math.abs(n))+" "+t("unitGb");
    };
    breakdown("disk-legend", [
      ["used", disk.used_pct+"%"], ["hourChange", change(1)], ["dayChange", change(24)]
    ]);
    $("disk-legend").firstElementChild.title = fmtGb(disk.used_gb);
    document.getElementById("disk-foot-label").textContent = disk.alert ? t("diskWarn") : t("diskOk").replace("/home", disk.mount);
    document.getElementById("disk-free-pct").textContent = `${disk.free_pct}%`;
  }

  function renderGpus(cards) {
    const memory = n => n == null ? "—" : n < 1024 ? n+" MiB" : fmtGb(n/1024);
    const unit = (n, suffix) => n == null ? "—" : Math.round(n)+suffix;
    $("gpus").innerHTML = cards?.length ? cards.map(g => {
      const apps = g.processes;
      const rows = apps?.length ? apps.map(p => `
        <li class="${p.is_me ? "mine" : ""}">
          <strong>${esc(p.user || "—")}</strong>
          <span class="mono">PID ${p.pid} · ${esc(p.command || "—")}</span>
          <span class="mono nowrap">${memory(p.used_mib)}</span>
        </li>`).join("") : `<li>${t(apps ? "gpuNoJobs" : "gpuNoList")}</li>`;
      return `<article class="metric-block gpu-card">
        <div class="metric-top">
          <h3>GPU ${g.index} · ${esc(g.name.replace(/^NVIDIA /, ""))}</h3>
          <strong class="mono" title="${t("gpuUtil")}">${unit(g.util_pct,"%")}</strong>
        </div>
        <div class="stacked-bar" aria-hidden="true" ${g.util_pct == null ? "hidden" : ""}>
          <div class="seg-mine" style="width:${Math.min(100,g.util_pct)}%"></div>
        </div>
        <dl class="breakdown">
          <div><dt>${t("vram")}</dt><dd class="mono">${memory(g.used_mib)} / ${memory(g.total_mib)}</dd></div>
          <div><dt>${t("temperature")}</dt><dd class="mono">${unit(g.temp_c," °C")}</dd></div>
          <div><dt>${t("power")}</dt><dd class="mono">${unit(g.watts," W")}${g.limit_w == null ? "" : " / "+unit(g.limit_w," W")}</dd></div>
        </dl>
        <ul>${rows}</ul>
      </article>`;
    }).join("") : `<span class="muted">${t("gpuMissing")}</span>`;
  }

  function renderDiskScan(data) {
    const scan = data?.disk_scan;
    $("scan").disabled = !!data?.disk_scanning || scanning;
    const total = scan?.entries?.find(e => e.name === "~ (total)");
    $("disk-scan-heading").textContent = (scan?.path || data?.home || "~") + (total ? " · "+fmtGb(total.gb) : "");
    const scannedToday = scan && new Date(scan.scanned_at*1000).toDateString() === new Date().toDateString();
    $("disk-scan-time").title = stamp(scan?.scanned_at);
    $("disk-scan-time").textContent = [
      scan && (data?.disk_error ? t("cached") : t("diskScanUpdated"))+" "+(scannedToday ? fmtClock(scan.scanned_at) : stamp(scan.scanned_at)),
      $("scan").disabled && t("diskScanning")
    ].filter(Boolean).join(" · ");
    $("disk-error").hidden = !data?.disk_error || $("scan").disabled;
    $("disk-error").textContent = data?.disk_error ? t("scanFailed")+" · "+data.disk_error : "";
    const list = $("disk-scan-list");
    const entries = (scan?.entries || []).filter(e => e !== total).sort((a,b) => b.gb-a.gb);
    list.style.setProperty("--rows", Math.ceil(entries.length/2));
    list.innerHTML = entries.map(({name,gb}) => {
      // The disk scan rounds to 0.01 GiB. A reported zero can still contain files.
      const size = gb < 0.1 ? (gb === 0 ? "<0.01" : gb)+" GiB" : fmtGb(gb);
      return `<li><span>${esc(name)}</span><span class="mono nowrap">${esc(size)}</span></li>`;
    }).join("");
  }

  const detailed = new Set();

  function processTable(rows, full) {
    return `<table class="data-table procs-table">
      <thead><tr>
        <th>PID</th><th class="num">${t("colCores")}</th><th class="num">${t("colMem")}</th>
        <th class="num">${t("colElapsed")}</th><th>${t("colCommand")}</th>
      </tr></thead>
      <tbody>${rows.map(p => `<tr>
        <td class="mono nowrap">${p.pid}</td>
        <td class="num mono nowrap">${p.cores}</td>
        <td class="num mono nowrap">${p.rss_gb}</td>
        <td class="num mono nowrap">${fmtDuration(p.etimes,true)}</td>
        <td class="cmd-cell mono">${esc(full ? p.args : p.short_cmd || p.args)}</td>
      </tr>`).join("")}</tbody></table>`;
  }

  $("job-list").parentElement.addEventListener("click", event => {
    const button = event.target.closest("[data-process]");
    if (!button || !state.lastData?.snapshot) return;
    const key = button.dataset.process;
    if (detailed.has(key)) detailed.delete(key);
    else detailed.add(key);
    renderWorkflows(state.lastData.snapshot);
    document.querySelector(`[data-process="${key}"]`)?.focus({preventScroll:true});
  });

  function renderWorkflows(snap) {
    const container = document.getElementById("job-list");
    const workflows = snap.workflows || [];
    // A sample can reorder workflows. Keep reading positions with the process, not the row.
    const offsets = new Map();
    for (const table of container.parentElement.querySelectorAll(".table-wrap, #records")) {
      if (table.scrollTop) offsets.set(table.id, table.scrollTop);
    }

    $("job-count").textContent = workflows.length ? "("+workflows.length+")" : "";
    if (workflows.length === 0) {
      container.innerHTML = `<p class="empty-state">${esc(t("noJobs"))}</p>`;
    } else {
      container.innerHTML = workflows
        .map((wf) => {
          const statusKey = wf.status === "error" ? "jobFailed" : wf.status === "stalled" ? "jobStalled" : "jobRunning";
          const dotState = wf.status === "error" ? "error" : wf.status === "stalled" ? "paused" : "live";
          const hasProgress = wf.finished_steps !== null && wf.total_steps !== null && wf.total_steps > 0;
          const pct = hasProgress ? (wf.progress_pct ?? Math.round((wf.finished_steps / wf.total_steps) * 100)) : 0;
          const progressHtml = hasProgress
            ? `
              <div class="job-progress-row">
                <div class="progress-track" aria-hidden="true">
                  <div class="progress-fill" style="width:${Math.min(100, pct)}%"></div>
                </div>
                <span class="mono nowrap">${wf.finished_steps} / ${wf.total_steps} ${t("jobSteps")} · ${fmtCores(pct)}%</span>
              </div>
            `
            : `<p class="muted" style="margin:0;font-size:.875rem">${esc(t("jobNoProgress"))}</p>`;

          const key = `wf-${wf.pid}-${wf.start || 0}`;
          const expanded = detailed.has(key);
          const groups = new Map();
          for (const child of wf.children || []) {
            const name = child.short_cmd || String(child.pid);
            groups.set(name, (groups.get(name) || 0) + 1);
          }
          const processes = [...groups].map(([name, count]) =>
            esc(name) + (count > 1 ? " ×"+count : ""));
          const rules = wf.rules?.length ? wf.rules.join(", ") : wf.latest_rule;
          const info = [wf.cwd, "PID "+wf.pid,
            wf.log_age_s != null && t("jobLogAge")+" · "+fmtAgo(wf.log_age_s),
            wf.progress_at && t("progress")+" · "+stamp(wf.progress_at)
          ].filter(Boolean).join("\n");

          return `
            <article class="job-card" data-status="${esc(wf.status)}">
              <div class="job-head">
                <div class="job-title-group">
                  <h3 class="job-name mono" title="${esc(info)}">${esc(wf.name)}</h3>
                  <span class="job-status-text">
                    <span class="status-dot" data-state="${dotState}"></span>
                    ${esc(t(statusKey))}
                  </span>
                </div>
                <div class="job-metrics mono">
                  <span><strong>${fmtCores(wf.cores)}</strong> ${esc(t("unitCores"))}</span>
                  <span><strong>${fmtGb(wf.rss_gb)}</strong> RSS</span>
                  <span>${esc(t("jobElapsed"))} <strong>${fmtDuration(wf.elapsed_s)}</strong></span>
                </div>
              </div>
              ${progressHtml}
              ${rules || processes.length ? `<div class="job-meta-row">
                ${rules ? `<span class="mono" title="${t(wf.rules?.length ? "rules" : "jobRule")}">${esc(rules)}</span>` : ""}
                ${processes.length ? `<button class="process-toggle" data-process="${key}" aria-expanded="${expanded}" aria-controls="table-${key}">
                  <span>${processes.join(" · ")}</span>
                  <span>${t(expanded ? "hideDetails" : "processDetails")} (${wf.children.length})</span>
                </button>` : ""}
              </div>` : ""}
              ${processes.length ? `<div class="table-wrap" id="table-${key}" ${expanded ? "" : "hidden"}>
                ${expanded ? processTable(wf.children, true) : ""}
              </div>` : ""}
            </article>
          `;
        })
        .join("");
    }

    const recent = state.lastData.recent || [];
    $("recent").hidden = !recent.length;
    $("records").innerHTML = recent.map(r => {
      const info = `${t("start")} ${stamp(r.started)}\n${t("peak")} ${fmtCores(r.peak_cores)} ${t("unitCores")} · RSS ${fmtGb(r.peak_rss_gb)}`;
      return `<div class="record" data-result="${esc(r.status)}" title="${esc(info)}">
        <strong>${esc(r.name)}</strong><span class="result">${t(r.status)}</span>
        <span class="mono">${r.total_steps ? r.finished_steps+" / "+r.total_steps : "—"}</span>
        <time>${stamp(r.ended)}</time>
        ${r.error_summary ? `<span class="danger-text">${esc(r.error_summary)}</span>` : ""}
      </div>`;
    }).join("");
    const others = snap.other_my_procs || [];
    const block = document.getElementById("other-procs-block");
    const heading = document.getElementById("other-procs-heading");
    block.hidden = !others.length;
    const full = detailed.has("other");
    heading.textContent = `${t("otherProcsHeading")} (${others.length})`;
    const toggle = block.querySelector("button");
    toggle.textContent = t(full ? "shortCommand" : "fullCommand");
    $("other-table").innerHTML = others.length ? processTable(others, full) : "";
    for (const [id, top] of offsets) {
      const table = $(id);
      if (table && !table.hidden) table.scrollTop = top;
    }
  }

  function renderUsers(snap) {
    $("h-users").title = t("rssNote");
    const users = [...snap.users].sort((a,b) => b[state.sort]-a[state.sort]);
    for (const id of ["cores","rss_gb"]) {
      const header = $(id).parentElement;
      if (id === state.sort) header.setAttribute("aria-sort", "descending");
      else header.removeAttribute("aria-sort");
    }
    function metric(value, capacity) {
      const pct = capacity > 0 ? 100 * value / capacity : null;
      const share = pct == null ? "—" : (pct > 0 && pct < .1 ? "<0.1" : fmtCores(pct))+"%";
      const amount = value > 0 && value < .1 ? value.toFixed(2) : value.toFixed(1);
      return `<td class="num user-metric">${amount} <span class="share">${esc(share)}</span></td>`;
    }
    $("users-tbody").innerHTML = users.map(u => `
      <tr class="${u.is_me ? "is-me" : ""}">
        <th class="user-name" scope="row">${esc(u.user)}</th>
        <td class="user-command mono">${esc(u.top_cmd)}</td>
        <td class="num user-active">${u.active_procs}</td>
        ${metric(u.cores, snap.cpu.total_cores)}
        ${metric(u.rss_gb, snap.memory.total_gb)}
      </tr>`).join("");
  }


  function renderTrends() {
    const points = state.lastHistory;
    const end = Math.max(Date.now()/1000, points.at(-1)?.ts || 0);
    const span = state.rangeHours*3600;
    const label = f => {
      const ts = end - (1-f)*span;
      const date = new Date(ts*1000);
      const day = (date.getMonth()+1)+"/"+date.getDate();
      if (span > 86400) return day;
      return (span === 86400 && f !== .5 ? day+" " : "")+fmtClock(ts).slice(0,5);
    };

    // All three plots use the same samples. Never interpolate across missing polls.
    const cursors = [];
    let selected = -1;
    function select(index) {
      if (index === selected) return;
      selected = index;
      const point = points[index];
      const time = point ? stamp(point.ts) : "";
      for (const draw of cursors) draw(point, time);
    }

    const cards = state.lastData?.snapshot?.gpus || [];
    const vram = Math.max(0,...cards.map(g => (g.total_mib || 0)/1024));
    for (const [id, total, mine, base] of [
      ["cpu","total_used_cores","mine_cores",state.lastData?.snapshot?.cpu.total_cores],
      ["mem","mem_used_gb","mem_mine_gb",state.lastData?.snapshot?.memory.total_gb],
      ["disk","disk_free_gb",null,0],
      ["gpu","gpu1_pct","gpu0_pct",100],
      ["vram","gpu1_gib","gpu0_gib",Math.ceil(vram)]
    ]) {
      const box = $("chart-"+id+"-container");
      if (!box) continue;
      const title = box.parentElement.querySelector("h3");
      const key = box.parentElement.querySelector(".chart-key");
      const gpu = id === "gpu" || id === "vram";
      const values = points.flatMap(p => mine ? [p[total],p[mine]] : [p[total]]).filter(Number.isFinite);
      if (!values.length || (!gpu && points.length < 2)) {
        title.removeAttribute("title");
        key.replaceChildren();
        box.textContent = t("chartNoData");
        continue;
      }
      const personal = gpu ? "GPU 0" : t(id==="mem" ? "legendRSS" : "legendMine");
      const combined = gpu ? "GPU 1" : t("legendTotal");
      const format = n => id==="vram" && n>0 && n<1 ? fmtCores(n*1024)+" MiB" : fmtCores(n);
      const stats = k => (state.stats[k] || []).map(format).join(" / ") || "—";
      title.title = [t("stats"), (mine ? combined+" · " : "")+stats(total),
        mine && personal+" · "+stats(mine)].filter(Boolean).join("\n");
      key.innerHTML = mine ? `<span>${personal}</span><span class="total">${combined}</span>` : "<span hidden></span>";
      const width = Math.max(210,box.clientWidth);
      const left = 47, right = width-5, plot = right-left;
      const x = p => right - (end-p.ts)*plot/span;

      const bottom = mine ? 0 : Math.max(0, Math.floor(Math.min(...values))-1);
      const top = Math.max(bottom+1,base || 0,Math.ceil(Math.max(...values)));
      const y = n => 136 - (n-bottom)*126/(top-bottom);
      function series(field, name) {
        if (!field) return "";
        const groups = [];
        let group;
        for (const point of points) {
          if (!Number.isFinite(point[field])) { group = null; continue; }
          if (!group || point.gap) { group = []; groups.push(group); }
          group.push(point);
        }
        return groups.map(group => {
          const xy = group.map(p => x(p).toFixed(2)+","+y(p[field]).toFixed(2));
          if (group.length === 1) return `<circle class="chart-line-${name}" cx="${x(group[0])}" cy="${y(group[0][field])}" r="1"/>`;
          return `<path class="chart-area-${name}" d="M${x(group[0])},136 L${xy.join(" L")} L${x(group.at(-1))},136 Z"/>
            <polyline class="chart-line-${name}" points="${xy.join(" ")}"/>`;
        }).join("");
      }
      const ticks = width < 260 && span === 86400 ? [0,1] : [0,.5,1];
      box.innerHTML = `<svg class="chart-svg" viewBox="0 0 ${width} 163" role="img" aria-label="${esc(title.textContent)}" tabindex="0">
        ${[bottom,(bottom+top)/2,top].map(v => `
          <line class="chart-grid-line" x1="${left}" x2="${right}" y1="${y(v)}" y2="${y(v)}"/>
          <text class="chart-axis-text" x="${left-6}" y="${y(v)+4}" text-anchor="end">${fmtCores(v)}</text>`).join("")}
        <g class="times">${ticks.map(f => `<text class="chart-axis-text" x="${left+plot*f}" y="157"
          text-anchor="${f===0?"start":f===1?"end":"middle"}">${label(f)}</text>`).join("")}</g>
        ${gpu ? series(mine,"mine")+series(total,"total") : series(total,mine?"total":"mine")+series(mine,"mine")}
        <g class="marker" visibility="hidden">
          <line class="cursor" y1="10" y2="136"/>
          <circle fill="${mine ? "var(--series)" : "var(--ink)"}" r="3.5"/>
          ${mine ? '<circle fill="var(--ink)" r="3.5"/>' : ""}
        </g>
        <text class="readout" x="${width/2}" y="157" text-anchor="middle"></text>
      </svg>`;
      const svg = box.firstElementChild;
      const marker = svg.querySelector(".marker");
      const times = svg.querySelector(".times");
      const readout = svg.querySelector(".readout");
      cursors.push((p, time) => {
        marker.setAttribute("visibility", p ? "visible" : "hidden");
        times.setAttribute("visibility", p ? "hidden" : "visible");
        readout.textContent = time;
        if (mine) key.firstElementChild.textContent = p ? format(p[mine]) : personal;
        key.lastElementChild.hidden = !p && !mine;
        key.lastElementChild.textContent = p ? format(p[total]) : combined;
        if (!p) return;
        marker.setAttribute("transform",`translate(${x(p)} 0)`);
        for (const [i, field] of [total, mine].entries()) {
          if (!field) continue;
          const dot = marker.children[i+1];
          dot.style.display = Number.isFinite(p[field]) ? "" : "none";
          if (Number.isFinite(p[field])) dot.setAttribute("cy", y(p[field]));
        }
      });
      svg.onpointerleave = svg.onblur = () => select(-1);
      svg.onpointerdown = svg.onpointermove = event => {
        const pos = new DOMPoint(event.clientX,event.clientY).matrixTransform(svg.getScreenCTM().inverse()).x;
        const target = end-(right-pos)*span/plot;
        let lo=0, hi=points.length-1;
        while (lo < hi) {
          const mid = (lo+hi) >> 1;
          if (points[mid].ts < target) lo=mid+1;
          else hi=mid;
        }
        const i = lo && target-points[lo-1].ts < points[lo].ts-target ? lo-1 : lo;
        const interval = state.lastData?.demo ? 600 : state.lastData?.interval_s || 60;
        const inGap = points[lo].gap || target < points[0].ts || target > points.at(-1).ts;
        const tolerance = inGap ? Math.max(1, plot*interval/span) : 6;
        select(Math.abs(x(points[i])-pos) <= tolerance ? i : -1);
      };
      svg.onkeydown = event => {
        if (event.key === "Escape") select(-1);
        if (!["ArrowLeft","ArrowRight"].includes(event.key)) return;
        event.preventDefault();
        const next = selected < 0 ? points.length-1 : selected+(event.key==="ArrowLeft"?-1:1);
        select(Math.min(points.length-1,Math.max(0,next)));
      };
    }
  }

  let trendWidth = 0;
  new ResizeObserver(([entry]) => {
    if (entry.contentRect.width === trendWidth) return;
    trendWidth = entry.contentRect.width;
    renderTrends();
  }).observe($("chart-cpu-container"));

  let scanning = false, timer;
  function renderAll() {
    applyStaticI18n();
    const data = state.lastData;
    renderStatus(data);
    if (data?.snapshot) {
      renderOverview(data.snapshot);
      renderGpus(data.snapshot.gpus);
      renderWorkflows(data.snapshot);
      renderUsers(data.snapshot);
    }
    renderDiskScan(data);
    renderTrends();
    $("feedback").textContent = data?.menu_failed ? t("menuFailed") : "";
    document.querySelectorAll("[data-range]").forEach(btn => btn.setAttribute("aria-pressed",+btn.dataset.range===state.rangeHours));
  }

  async function request(path, payload) {
    const res = await fetch("/api/"+path, {
      method: payload ? "POST" : "GET", cache:"no-store",
      headers: {"X-Lab-Monitor":"1"}, body:payload && JSON.stringify(payload),
      signal: AbortSignal.timeout(path==="disk-scan"?315000:35000)
    });
    if (!res.ok) throw Error("HTTP "+res.status);
    return res.json();
  }
  async function history() {
    const seq = ++state.histSeq;
    try {
      const data = await request("history?hours="+state.rangeHours);
      if (seq !== state.histSeq) return;
      state.lastHistory = data.points;
      state.stats = data.stats || {};
      $("chart-error").textContent = "";
      renderTrends();
    } catch {
      if (seq === state.histSeq) $("chart-error").textContent = t("historyFailed");
    }
  }
  async function refresh(path="snapshot",payload) {
    clearTimeout(timer);
    const seq = ++state.reqSeq;
    $("refresh").disabled = true;
    try {
      const data = await request(path,payload);
      if (seq !== state.reqSeq) return;
      state.lastData = data;
    } catch (e) {
      if (seq !== state.reqSeq) return;
      state.lastData = {...state.lastData,ok:false,error:String(e)};
    }
    const data = state.lastData;
    $("refresh").disabled = false;
    const interval = 1000*(data.interval_s || 60);
    const untilNext = data.received ? interval + 1000 + data.received*1000 - Date.now() : interval;
    const delay = data.error ? 10000 : !data.snapshot || data.disk_scanning ? 2000 : Math.max(2000, Math.min(interval,untilNext));
    timer = setTimeout(() => refresh(), delay);
    renderAll();
    history();
  }
  $("refresh").onclick = () => refresh("refresh",{});
  $("scan").onclick = async () => {
    scanning = true;
    renderDiskScan(state.lastData);
    try { await request("disk-scan",{}); }
    catch (e) { $("disk-scan-time").textContent = String(e); }
    finally { scanning = false; refresh(); }
  };
  for (const key of ["cores","rss_gb"]) $(key).onclick = () => {
    localStorage.setItem("sort",state.sort=key);
    if (state.lastData?.snapshot) renderUsers(state.lastData.snapshot);
  };
  document.querySelectorAll("[data-range]").forEach(btn => btn.onclick = () => {
    localStorage.setItem("range",state.rangeHours=+btn.dataset.range);
    state.lastHistory = [];
    renderAll();
    history();
  });
  document.addEventListener("visibilitychange", () => {if (!document.hidden) refresh();});
  setInterval(() => renderStatus(state.lastData),5000);
  renderAll();
  refresh();
})();
