"use strict";

const TARGET = { fileKey: "nzkECTQTH3OIPZijbMHmBt", anchorId: "87:2" };
const AREA = { name: "玄晖控制台 · 桌面深色迭代", width: 1416, height: 1320 };
const MARK = { namespace: "xuanhuiDesktop", key: "importSource", value: "87:2/desktop-dark" };
const DEVICE = "玄晖 · 书桌主灯";
const OFFLINE_DEVICE = "玄晖 · 客厅阅读灯";
const SAMPLE = { brightness: 62, kelvin: 3286, volts: 20, amps: 3, budgetWatts: 54 };
const C = {
  canvas: "#16181D", surface: "#1D2026", inset: "#171A20", control: "#282D36",
  border: "#2C323C", divider: "#262B33", edge: "#3B4350", text: "#F1F3F7",
  secondary: "#B9C1CF", muted: "#989FAE", accent: "#84B7FF", accentSoft: "#273B55",
  sliderMuted: "#5E687A", warn: "#F3C47B", warmBg: "#322B23", error: "#F3A5A8",
  errorBg: "#352729", errorEdge: "#59383D", success: "#88D7B2", onAccent: "#101B2B",
  disabledButton: "#36393F", disabledText: "#7D8085",
};
const WARM = "#F0AB67";
const PALE = "#FAEBD5";
const COOL = "#9ACBFF";
const QUICK_HEIGHT = 232;
const SCREENS = [
  { name: "快捷控灯 · 离线", number: "01", w: 320, h: QUICK_HEIGHT, x: 24, y: 164 },
  { name: "快捷控灯 · 正常", number: "02", w: 320, h: QUICK_HEIGHT, x: 368, y: 164 },
  { name: "设备管理 · 本机设置", number: "03", w: 680, h: 448, x: 712, y: 164 },
  { name: "设备管理 · 设备概览", number: "04", w: 960, h: 640, x: 24, y: 656 },
];
const captionText = ({ number, w, h }) => `${number}  /  ${w} × ${h}`;
const ICON = {
  lamp: "M6.1 10.6c0-1.1-2-1.85-2-4.05a3.9 3.9 0 0 1 7.8 0c0 2.2-2 2.95-2 4.05ZM6.45 13.35h3.1",
  chevron: "M5 6.7l3 3 3-3",
  power: "M8 2v5.2M4.35 4a5.4 5.4 0 1 0 7.3 0",
  info: "M13.7 8A5.7 5.7 0 1 1 2.3 8a5.7 5.7 0 1 1 11.4 0ZM8 7.45v3.2M8 5.2v.15",
  check: "M13.7 8A5.7 5.7 0 1 1 2.3 8a5.7 5.7 0 1 1 11.4 0ZM5.5 8l1.75 1.75 3.25-3.4",
  bolt: "M8.85 1.85 3.5 8.6h4.1l-.45 5.55 5.35-7h-4.1l.45-5.3Z",
  tune: "M2 5h5m3 0h4M2 11h2m3 0h7M7 5a1.5 1.5 0 1 0 3 0 1.5 1.5 0 1 0-3 0ZM4 11a1.5 1.5 0 1 0 3 0 1.5 1.5 0 1 0-3 0Z",
  plus: "M3.4 8h9.2M8 3.4v9.2",
  overview: "M2.6 3h4.5v4H2.6zM9 3h4.4v4H9zM2.6 9h4.5v4H2.6zM9 9h4.4v4H9z",
  network: "M2.1 5.8a9.45 9.45 0 0 1 11.8 0M4.2 8.55a6 6 0 0 1 7.6 0m-5.53 2.6a2.7 2.7 0 0 1 3.46 0M8 13.2v.1",
  home: "M2.15 7.6 8 2.7l5.85 4.9M3.7 6.35v6.95h8.6V6.35M6.45 13.3V9.5h3.1v3.8",
  update: "M8 2.25v8M4.85 7.45 8 10.6l3.15-3.15M3 12v1.5h10V12",
  logout: "M7 3H3v10h4M6.5 8h7m-3-3 3 3-3 3",
};

async function loadFonts() {
  const normalize = (name) => name.toLowerCase().replace(/[\s-]/g, "");
  const fontKey = (family, style) => `${normalize(family)}/${normalize(style)}`;
  const faces = new Map();
  try {
    for (const { fontName } of await figma.listAvailableFontsAsync()) {
      faces.set(fontKey(fontName.family, fontName.style), fontName);
    }
  } catch {
    // The standard Figma fallback below also works without a font inventory.
  }
  const cjk = ["Noto Sans SC", "Noto Sans CJK SC", "PingFang SC", "苹方-简", "Source Han Sans SC",
    "Source Han Sans CN", "思源黑体 CN", "Microsoft YaHei", "微软雅黑", "Heiti SC", "Arial Unicode MS"];
  const mono = ["JetBrains Mono", "IBM Plex Mono", "SF Mono", "Menlo", "Consolas", "Roboto Mono", "Courier New"];
  const regularStyles = ["Regular", "Normal", "Book", "Medium"];
  async function pick(families, styles) {
    for (const family of families) {
      for (const style of styles) {
        const listed = faces.get(fontKey(family, style));
        if (!listed && family !== "Inter" && faces.size) continue;
        const font = listed || { family, style };
        try {
          await figma.loadFontAsync(font);
          return font;
        } catch {
          // A face can be listed but unavailable when a plugin tries to use it.
        }
      }
    }
    return null;
  }
  const cjkFace = await pick(cjk, regularStyles);
  const regular = cjkFace || await pick(["Inter"], regularStyles);
  if (!regular) throw new Error("无法加载正文或回退字体；未写入画板。");
  const strong = await pick([regular.family], ["SemiBold", "Semi Bold", "Medium", "Bold"]) || regular;
  return { regular, strong, mono: await pick(mono, regularStyles) || regular, hasCjk: Boolean(cjkFace) };
}

function owningPage(node) {
  while (node && node.type !== "PAGE") node = node.parent;
  return node;
}

function hasImport(page) {
  return Boolean(page.findOne((node) => (node.type === "SECTION" || node.type === "FRAME") &&
    node.getSharedPluginData(MARK.namespace, MARK.key) === MARK.value));
}

function occupiedBounds(node) {
  const bounds = [node.absoluteBoundingBox, node.absoluteRenderBounds]
    .filter((box) => box && [box.x, box.y, box.width, box.height].every(Number.isFinite))
    .map((box) => ({ left: box.x, right: box.x + box.width, top: box.y, bottom: box.y + box.height }));
  if (node.type === "SECTION") {
    for (const child of node.children) {
      const childBounds = occupiedBounds(child);
      if (childBounds) bounds.push(childBounds);
    }
  }
  if (!bounds.length) return null;
  return {
    left: Math.min(...bounds.map((box) => box.left)),
    right: Math.max(...bounds.map((box) => box.right)),
    top: Math.min(...bounds.map((box) => box.top)),
    bottom: Math.max(...bounds.map((box) => box.bottom)),
  };
}

function placeBeside(page, anchor) {
  const gap = 112;
  const nextGridX = (x) => Math.ceil(x / 8) * 8;
  const boxes = page.children.map(occupiedBounds).filter(Boolean);
  if (anchor === page) {
    const right = boxes.reduce((bound, box) => Math.max(bound, box.right), boxes[0]?.right ?? 0);
    const top = boxes.reduce((bound, box) => Math.min(bound, box.top), boxes[0]?.top ?? 0);
    return { x: nextGridX(right + gap), y: Math.floor(top / 8) * 8 };
  }
  let ancestor = anchor;
  while (ancestor.parent && ancestor.parent.type !== "PAGE") ancestor = ancestor.parent;
  const neighbor = occupiedBounds(ancestor) || occupiedBounds(anchor);
  const y = Math.floor((neighbor?.top ?? 0) / 8) * 8;
  let x = nextGridX((neighbor?.right ?? 0) + gap);
  const blockers = boxes.filter((box) => box.top < y + AREA.height + gap && box.bottom > y - gap)
    .sort((a, b) => a.left - b.left);
  for (const box of blockers) {
    if (box.left >= x + AREA.width + gap) break;
    x = Math.max(x, nextGridX(box.right + gap));
  }
  return { x, y };
}

function uniqueAreaName(page) {
  const names = new Set(page.children.map((node) => node.name));
  let name = AREA.name;
  let counter = 2;
  while (names.has(name)) name = `${AREA.name}（${counter++}）`;
  return name;
}

function rgb(hex) {
  return {
    r: parseInt(hex.slice(1, 3), 16) / 255,
    g: parseInt(hex.slice(3, 5), 16) / 255,
    b: parseInt(hex.slice(5, 7), 16) / 255,
  };
}

function paint(color, opacity = 1) {
  return [{ type: "SOLID", color: rgb(color), opacity }];
}

function gradient(...stops) {
  return [{
    type: "GRADIENT_LINEAR", gradientTransform: [[1, 0, 0], [0, 1, 0]],
    gradientStops: stops.map(([position, color]) => ({ position, color: { ...rgb(color), a: 1 } })),
  }];
}

function stroke(node, color) {
  node.strokes = paint(color);
  node.strokeWeight = 1;
  node.strokeAlign = "INSIDE";
}

function buildArea(page, position, fonts) {
  const created = [];
  const hasAutoLayout = (node) => node.layoutMode && node.layoutMode !== "NONE";
  function add(node, parent, name) {
    created.push(node);
    if (node.parent?.id !== parent.id) parent.appendChild(node);
    node.name = name;
    return node;
  }

  function frame(parent, name, w, h, {
    mode, x = 0, y = 0, fill, border, radius = 0, gap = 0, pad = [0, 0, 0, 0],
    justify = "MIN", align = mode === "HORIZONTAL" ? "CENTER" : "MIN",
  } = {}) {
    const node = add(figma.createFrame(), parent, name);
    node.fills = fill ? paint(fill) : [];
    node.clipsContent = false;
    node.cornerRadius = radius;
    if (border) stroke(node, border);
    if (!hasAutoLayout(parent)) {
      node.x = x;
      node.y = y;
    }
    if (mode) {
      node.layoutMode = mode;
      node.primaryAxisSizingMode = "FIXED";
      node.counterAxisSizingMode = "FIXED";
      node.primaryAxisAlignItems = justify;
      node.counterAxisAlignItems = align;
      node.itemSpacing = gap;
      [node.paddingTop, node.paddingRight, node.paddingBottom, node.paddingLeft] = pad;
    }
    node.resize(w ?? 1, h ?? 1);
    if (mode && w == null) node.layoutSizingHorizontal = "HUG";
    if (mode && h == null) node.layoutSizingVertical = "HUG";
    return node;
  }

  const row = (p, name, w, h, opts) => frame(p, name, w, h, { ...opts, mode: "HORIZONTAL" });
  const column = (p, name, w, h, opts) => frame(p, name, w, h, { ...opts, mode: "VERTICAL" });
  function fullWidth(node) {
    node.layoutSizingHorizontal = "FILL";
    return node;
  }

  function text(parent, value, {
    size = 12, line = 16, color = C.text, face = "regular", x = 0, y = 0, w, right = false,
  } = {}) {
    const node = add(figma.createText(), parent, value);
    node.fontName = fonts[face];
    node.fontSize = size;
    node.lineHeight = { unit: "PIXELS", value: line };
    node.fills = paint(color);
    node.textAutoResize = "WIDTH_AND_HEIGHT";
    node.characters = value;
    if (w != null) {
      node.resize(w, node.height);
      node.textAutoResize = "HEIGHT";
      if (right) node.textAlignHorizontal = "RIGHT";
    }
    if (!hasAutoLayout(parent)) {
      node.x = x;
      node.y = y;
    }
    return node;
  }

  function box(parent, name, w, h, fill, { x = 0, y = 0, radius = 0, absolute = false } = {}) {
    const node = add(figma.createRectangle(), parent, name);
    node.resize(w, h);
    node.cornerRadius = radius;
    node.fills = typeof fill === "string" ? paint(fill) : fill;
    if (absolute) node.layoutPositioning = "ABSOLUTE";
    if (absolute || !hasAutoLayout(parent)) {
      node.x = x;
      node.y = y;
    }
    return node;
  }

  function dot(parent, name, size, color, x = 0, y = 0) {
    const node = add(figma.createEllipse(), parent, name);
    node.resize(size, size);
    node.fills = paint(color);
    if (!hasAutoLayout(parent)) {
      node.x = x;
      node.y = y;
    }
    return node;
  }

  function icon(parent, key, color = C.secondary, size = 14) {
    // SVG only describes the icon geometry; Figma imports it as editable vector layers.
    const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" width="${size}" height="${size}">` +
      `<path d="${ICON[key]}" fill="none" stroke="${color}" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
    return add(figma.createNodeFromSvg(svg), parent, `图标 / ${key}`);
  }

  function button(parent, label, { w, h = 30, symbol, swatch, color = C.text, fill, border, padding = 10 } = {}) {
    const node = row(parent, label, w, h, {
      justify: "CENTER", gap: 5, pad: w == null ? [0, padding, 0, padding] : [0, 0, 0, 0],
      fill, border, radius: 6,
    });
    if (symbol) icon(node, symbol, color, 14);
    if (swatch) dot(node, "色温示意", 9, swatch);
    text(node, label, { color, face: "strong" });
    return node;
  }

  function status(parent, label, color) {
    const node = row(parent, "连接状态", null, 15, { gap: 5 });
    dot(node, "状态圆点", 5, color);
    text(node, label, { size: 11, line: 15, color: C.secondary });
  }

  function deviceTile(parent, size) {
    const node = row(parent, "设备图标", size, size, {
      justify: "CENTER", fill: C.control, radius: size === 32 ? 8 : 7,
      border: size === 32 ? C.border : undefined,
    });
    icon(node, "lamp", C.secondary, 16);
  }

  function power(parent, online) {
    const node = row(parent, online ? "电源 · 已开启" : "电源 · 不可用", 32, 32, {
      justify: "CENTER", fill: online ? C.warmBg : C.control, border: C.edge, radius: 8,
    });
    icon(node, "power", online ? C.warn : C.muted, 16);
  }

  function spacer(parent, height) {
    frame(parent, "留白", 1, height);
  }

  function divider(parent, color = C.divider) {
    fullWidth(box(parent, "分隔线", 1, 1, color));
  }

  function lightGroup(parent, w, online, rowHeight = 36) {
    const panel = fullWidth(column(parent, "灯光调节", w, null, {
      fill: C.inset, border: C.border, radius: 10, pad: [1, 11, 1, 11],
    }));
    const { brightness, kelvin } = SAMPLE;
    for (const [label, value, amount] of [
      ["亮度", `${brightness}%`, (brightness - 1) / 99],
      ["色温", `${kelvin} K`, (kelvin - 2700) / 2300],
    ]) {
      const isBrightness = label === "亮度";
      if (!isBrightness) divider(panel);
      const trackInset = 10;
      const railW = w - 22 - 24 - 8 - 52;
      const trackW = railW - 2 * trackInset;
      const slider = fullWidth(row(panel, label, w - 22, rowHeight));
      text(slider, label, { w: 24, color: C.secondary });
      frame(slider, "标签间距", 8, 1);
      const rail = fullWidth(frame(slider, `${label}滑轨`, railW, 12));
      text(slider, online ? value : "—", { w: 52, face: "mono", right: true, color: online ? C.text : C.muted });
      const track = box(rail, "轨道", trackW, 6, online && !isBrightness
        ? gradient([0, WARM], [0.5, PALE], [1, COOL])
        : online ? C.sliderMuted : C.control, { x: trackInset, y: 3, radius: 3 });
      track.constraints = { horizontal: "STRETCH", vertical: "CENTER" };
      if (online) {
        const thumbX = trackW * amount;
        if (isBrightness) {
          // The Flutter gradient spans the full track and is clipped at 62%.
          const fill = box(rail, "当前亮度", thumbX, 6, gradient([0, WARM], [1, "#F6C58B"]), { x: trackInset, y: 3, radius: 3 });
          fill.constraints = { horizontal: "SCALE", vertical: "CENTER" };
        }
        const indicator = frame(rail, "滑块位置", 1, 12, { x: trackInset + thumbX });
        indicator.constraints = { horizontal: "SCALE", vertical: "CENTER" };
        const thumb = dot(indicator, "滑块", 12, C.text, -5.5);
        thumb.constraints = { horizontal: "CENTER", vertical: "CENTER" };
      }
    }
  }

  function quickPanel(parent, { name, x, y, w, h }, online) {
    const board = column(parent, name, w, h, {
      x, y, fill: C.canvas, border: C.border, radius: 10, pad: [12, 12, 12, 12],
    });
    board.clipsContent = true;
    const header = fullWidth(row(board, "设备与电源", 296, 36));
    deviceTile(header, 32);
    const picker = fullWidth(row(header, "灯具切换 · 已折叠", 224, 36, { gap: 4, pad: [0, 6, 0, 10] }));
    const identity = column(picker, "设备信息", null, null);
    text(identity, online ? DEVICE : OFFLINE_DEVICE, { face: "strong", size: 13, line: 18 });
    status(identity, online ? "模拟 · LAN" : "离线", online ? C.warn : C.error);
    icon(picker, "chevron", C.muted, 14);
    frame(header, "电源间距", 8, 1);
    power(header, online);
    spacer(board, 10);
    lightGroup(board, 296, online);

    spacer(board, 8);
    const state = fullWidth(row(board, online ? "供电提示" : "离线提示", 296, 34, {
      fill: C.inset, border: C.border, radius: 8, gap: 6, pad: [0, 9, 0, 9],
    }));
    icon(state, online ? "check" : "info", online ? C.success : C.warn, 14);
    fullWidth(text(state, online ? `PD ${SAMPLE.volts} V 供电正常` : "检查灯具电源和局域网。", {
      size: 11, line: 15, color: C.secondary, w: online ? 248 : 197,
    }));
    if (!online) button(state, "重试", { h: 24, color: C.accent, fill: C.accentSoft, border: C.edge });

    spacer(board, 8);
    const footer = fullWidth(column(board, "页脚", 296, null, { gap: 6 }));
    divider(footer, C.border);
    const actions = fullWidth(row(footer, "快捷入口", 296, 30, { justify: "SPACE_BETWEEN" }));
    button(actions, "设备管理", { symbol: "overview", padding: 6 });
    button(actions, "连接偏好", { symbol: "tune", padding: 6 });
    return board;
  }

  function route(parent, label, symbol, selected = false) {
    const item = fullWidth(row(parent, label, 169, 30, {
      pad: [0, 8, 0, 8], gap: 8, radius: 6, fill: selected ? C.accentSoft : undefined,
    }));
    const color = selected ? C.accent : C.secondary;
    icon(item, symbol, color, 14);
    text(item, label, { color, face: selected ? "strong" : "regular" });
  }

  function sidebar(parent, h, local) {
    const side = column(parent, "侧栏", 192, h, { fill: C.surface });
    side.layoutSizingVertical = "FILL";
    const chrome = fullWidth(row(side, "macOS 原生窗口控件占位", 192, 40, { gap: 8, pad: [0, 14, 0, 14] }));
    dot(chrome, "关闭", 10, C.error).opacity = 0.82;
    dot(chrome, "最小化", 10, C.warn).opacity = 0.82;
    dot(chrome, "缩放", 10, C.success).opacity = 0.82;

    const body = fullWidth(column(side, "侧栏导航", 192, h - 40, { pad: [10, 12, 12, 11] }));
    body.layoutSizingVertical = "FILL";
    const lamps = local ? [
      [DEVICE, "模拟", C.warn],
      ["玄晖 · 卧室台灯", "待配置功率", C.warn],
      [OFFLINE_DEVICE, "离线", C.error],
      ["玄晖 · 模拟灯具", "模拟", C.warn],
    ] : [[DEVICE, "LAN 已连接", C.success]];
    const devicesHeading = fullWidth(row(body, "灯具列表标题", 169, 24, { justify: "SPACE_BETWEEN" }));
    text(devicesHeading, `我的灯具 (${lamps.length})`, { size: 11, line: 15, face: "strong", color: C.secondary });
    button(devicesHeading, "添加灯具", { h: 24, symbol: "plus", fill: C.control, border: C.edge });
    spacer(body, 6);
    const devices = fullWidth(column(body, "灯具列表 · 滚动视口", 169, 44, { gap: 4 }));
    devices.layoutSizingVertical = "FILL";
    devices.clipsContent = true;
    for (const [name, label, color] of lamps) {
      const device = fullWidth(row(devices, name, 169, 44, {
        gap: 7, radius: 8, pad: [0, 7, 0, 7], fill: local ? C.inset : C.accentSoft,
      }));
      deviceTile(device, 26);
      const devText = fullWidth(column(device, "设备信息", 122, null));
      text(devText, name, { size: 12, line: 16, face: "strong" });
      status(devText, label, color);
    }

    spacer(body, 8);
    const routes = fullWidth(column(body, "管理和本机设置", 169, null));
    const deviceRoutes = fullWidth(column(routes, "此灯具的管理入口", 169, null, { gap: 2, pad: [0, 0, 2, 0] }));
    const routesHeading = fullWidth(row(deviceRoutes, "路由组标题", 169, 15, { pad: [0, 8, 0, 8] }));
    text(routesHeading, "此灯具", { size: 11, line: 15, color: C.muted });
    route(deviceRoutes, "设备概览", "overview", !local);
    route(deviceRoutes, "功率与亮度", "bolt");
    route(deviceRoutes, "网络与维护", "network");
    route(deviceRoutes, "智能家居", "home");
    route(deviceRoutes, "固件更新", "update");
    spacer(routes, 6);
    divider(routes, C.border);
    spacer(routes, 7);
    route(routes, "本机设置", "tune", local);
    const rule = box(side, "侧栏分隔线", 1, h, C.border, { x: 191, absolute: true });
    rule.constraints = { horizontal: "MAX", vertical: "STRETCH" };
  }

  function windowShell(parent, { name, x, y, w, h }, local) {
    const board = row(parent, name, w, h, { x, y, fill: C.canvas, border: C.border, radius: 10 });
    board.clipsContent = true;
    sidebar(board, h, local);
    const main = fullWidth(column(board, "主区域", w - 192, h));
    main.layoutSizingVertical = "FILL";
    const bar = fullWidth(row(main, "顶部标题栏", w - 192, 40, {
      pad: [0, 16, 0, 20], justify: "SPACE_BETWEEN", fill: C.surface,
    }));
    text(bar, local ? "本机设置" : "设备概览", { size: 13, line: 18, face: "strong" });
    if (!local) status(bar, "LAN 已连接", C.success);
    const rule = box(bar, "标题栏分隔线", w - 192, 1, C.border, { y: 39, absolute: true });
    rule.constraints = { horizontal: "STRETCH", vertical: "MAX" };
    return { board, main };
  }

  function pageHeading(parent, title, description) {
    const heading = fullWidth(column(parent, "页面标题", 400, null, { gap: 5 }));
    text(heading, title, { size: 20, line: 26, face: "strong" });
    text(heading, description, { color: C.secondary });
  }

  function segmented(parent) {
    const control = fullWidth(row(parent, "连接方式分段控件", 414, 32, {
      fill: C.inset, border: C.border, radius: 8, pad: [3, 3, 3, 3],
    }));
    for (const [index, label] of ["自动", "仅 LAN", "仅 BLE"].entries()) {
      const segment = fullWidth(button(control, label, { w: 136, h: 26, color: index === 0 ? C.accent : C.secondary,
        fill: index === 0 ? C.accentSoft : undefined }));
      segment.cornerRadius = 5;
    }
  }

  function settings(parent, spec) {
    const { board, main } = windowShell(parent, spec, true);
    const body = fullWidth(column(main, "本机设置内容", spec.w - 192, null, { pad: [16, 20, 16, 20], gap: 14 }));
    const content = fullWidth(column(body, "连接偏好内容列", 448, null, { gap: 14 }));
    content.maxWidth = 520;
    pageHeading(content, "连接偏好", "仅影响这台电脑，不会修改灯具配置。");
    const card = fullWidth(column(content, "本机配置组", 448, null, {
      fill: C.surface, border: C.border, radius: 10, pad: [17, 17, 17, 17],
    }));
    const connection = fullWidth(column(card, "连接方式", 414, null, { gap: 8 }));
    text(connection, "连接方式", { size: 13, line: 18, face: "strong" });
    segmented(connection);
    fullWidth(text(connection, "自动模式优先使用局域网；管理灯具和更新固件需要 LAN。", { w: 414, color: C.secondary }));
    spacer(card, 12);
    divider(card);
    spacer(card, 12);
    const mockRow = fullWidth(row(card, "模拟设备设置", 414, null, { justify: "SPACE_BETWEEN" }));
    const mockCopy = column(mockRow, "模拟设备说明", null, null, { gap: 2 });
    text(mockCopy, "模拟设备", { size: 13, line: 18, face: "strong" });
    text(mockCopy, "使用模拟灯具，不连接实机。", { size: 11, line: 15, color: C.muted });
    const toggleArea = row(mockRow, "模拟设备开关", 44, 32, { justify: "CENTER" });
    const toggle = frame(toggleArea, "模拟设备 · 开启", 36, 20, { fill: C.accent, radius: 10 });
    dot(toggle, "开关滑块", 14, C.onAccent, 19, 3);
    spacer(card, 16);
    const save = fullWidth(row(card, "保存操作", 414, 30, { justify: "MAX" }));
    button(save, "保存设置", { padding: 12, fill: C.disabledButton, color: C.disabledText }).name = "保存设置 · 未更改";
    return board;
  }

  function readout(parent, name, width, pairs) {
    const list = fullWidth(column(parent, name, width, null, {
      fill: C.inset, border: C.border, radius: 6, pad: [3, 11, 3, 11],
    }));
    for (const [index, [label, value]] of pairs.entries()) {
      if (index > 0) divider(list);
      const item = fullWidth(row(list, label, width - 22, 28, { justify: "SPACE_BETWEEN", gap: 8 }));
      text(item, label, { color: C.secondary });
      text(item, value, { face: /^[\x00-\x7f]+$/.test(value) ? "mono" : "regular" });
    }
  }

  function overview(parent, spec) {
    const { board, main } = windowShell(parent, spec, false);
    const body = fullWidth(column(main, "设备概览内容", 768, null, { pad: [16, 20, 16, 20], gap: 14 }));
    pageHeading(body, DEVICE, "通过局域网控制灯具，查看连接和供电状态。");
    const grid = fullWidth(row(body, "设备概览列", 728, null, { gap: 12, align: "MIN" }));
    const actionsW = 447.5;
    const factsW = 268.5;
    const pad = 15;
    const actionsInner = actionsW - 2 * pad;
    const factsInner = factsW - 2 * pad;
    const cardStyle = { fill: C.surface, border: C.border, radius: 10, pad: [pad, pad, pad, pad] };
    const actions = column(grid, "设备操作", actionsW, null, { gap: 12 });
    const light = fullWidth(column(actions, "灯光控制", actionsW, null, cardStyle));
    const cardHead = fullWidth(row(light, "灯光控制标题", actionsInner, 32, { justify: "SPACE_BETWEEN" }));
    text(cardHead, "灯光控制", { size: 15, line: 20, face: "strong" });
    power(cardHead, true);
    spacer(light, 10);
    lightGroup(light, actionsInner, true, 40);
    spacer(light, 8);
    const presets = fullWidth(row(light, "色温预设", actionsInner, 30, { gap: 6 }));
    for (const [label, kelvin, color] of [["暖光", 2700, "#FFB061"], ["自然光", 4000, "#FFF1D9"], ["冷光", 5000, "#A3D3FF"]]) {
      const preset = fullWidth(button(presets, label, { w: 134, swatch: color, fill: C.control, border: C.edge }));
      preset.name = `${label} · ${kelvin} K`;
    }
    spacer(light, 8);
    text(light, "灯已开启 · 亮度范围 1%–100%", { size: 11, line: 15, color: C.muted });

    const login = fullWidth(column(actions, "设备登录", actionsW, null, cardStyle));
    text(login, "设备登录", { size: 15, line: 20, face: "strong" });
    spacer(login, 6);
    fullWidth(text(login, "此灯具的密码保存在系统钥匙串。忘记密码不会更改灯具上的管理密码。", {
      w: actionsInner, size: 11, line: 15, color: C.muted,
    }));
    spacer(login, 8);
    const loginActions = fullWidth(row(login, "登录会话操作", actionsInner, 30, { gap: 8, justify: "MAX" }));
    button(loginActions, "退出登录", { symbol: "logout", fill: C.control, border: C.edge });
    button(loginActions, "忘记已保存密码", { color: C.error, fill: C.errorBg, border: C.errorEdge });

    const facts = column(grid, "连接与供电", factsW, null, cardStyle);
    text(facts, "连接与供电", { size: 15, line: 20, face: "strong" });
    spacer(facts, 8);
    readout(facts, "连接详情", factsInner, [
      ["连接状态", "LAN 已连接"], ["Wi-Fi 网络", "Studio_2.4G"],
      ["局域网地址", "192.168.1.108"], ["运行固件", "1.0.0 (ota_0)"],
    ]);
    spacer(facts, 10);
    const supply = fullWidth(row(facts, "供电标题", factsInner, 20, { justify: "SPACE_BETWEEN" }));
    text(supply, "供电详情", { size: 15, line: 20, face: "strong" });
    const badge = row(supply, "供电状态", null, 19, { fill: C.control, radius: 6, pad: [0, 7, 0, 7] });
    text(badge, "供电正常", { size: 11, line: 15, color: C.success });
    spacer(facts, 8);
    readout(facts, "供电读数", factsInner, [
      ["供电协议", "USB PD"], ["请求电压", `${SAMPLE.volts} V`], ["可用电流", `${SAMPLE.amps} A`],
      ["预计可用功率", `${SAMPLE.budgetWatts} W`], ["限亮原因", "未限亮"],
    ]);
    spacer(facts, 8);
    fullWidth(text(facts, "可用功率按请求电压和可用电流估算，非硬件实测。", { w: factsInner, size: 11, line: 15, color: C.muted }));
    spacer(facts, 8);
    const adjust = fullWidth(row(facts, "功率操作", factsInner, 30, { justify: "MAX" }));
    button(adjust, "调整功率与亮度", { fill: C.control, border: C.edge });
    return board;
  }

  try {
    const name = uniqueAreaName(page);
    const section = add(figma.createSection(), page, name);
    section.x = position.x;
    section.y = position.y;
    section.resizeWithoutConstraints(AREA.width, AREA.height);
    section.fills = paint(C.inset);
    text(section, "XUANHUI CONSOLE  /  DESKTOP", { x: 24, y: 24, size: 11, line: 15, face: "mono", color: C.accent });
    text(section, "玄晖控制台 · 桌面深色迭代", { x: 24, y: 46, size: 26, line: 34, face: "strong" });
    text(section, "快捷控灯、连接偏好与设备管理", { x: 24, y: 84, color: C.secondary });

    // Figma renders the native Frame name above each board. Text-only captions
    // add dimensions without creating a second visible Frame name.
    for (const screen of SCREENS) {
      text(section, captionText(screen), {
        x: screen.x, y: screen.y - 50, size: 11, line: 15, face: "mono", color: C.muted,
      });
    }
    const boards = [quickPanel(section, SCREENS[0], false), quickPanel(section, SCREENS[1], true),
      settings(section, SCREENS[2]), overview(section, SCREENS[3])];
    // Mark the boards as well as the section, so renaming or moving a board within this page is safe.
    for (const item of [section, ...boards]) item.setSharedPluginData(MARK.namespace, MARK.key, MARK.value);
    return section;
  } catch (error) {
    // Roll back only nodes that this run created, never via a document-wide undo.
    for (const node of created.reverse()) {
      try {
        if (!node.removed) node.remove();
      } catch {
        // Keep cleaning the other new nodes and report the original failure.
      }
    }
    throw error;
  }
}

async function run() {
  if (figma.editorType !== "figma") return "请在目标 Figma Design 文件中运行。";
  // Local development plugins normally cannot read fileKey. The operator must confirm the URL first.
  const fileKey = figma.fileKey;
  if (fileKey !== undefined && fileKey !== TARGET.fileKey) return "文件 Key 不匹配；未写入任何图层。";
  const anchor = await figma.getNodeByIdAsync(TARGET.anchorId);
  if (!anchor || anchor.removed || anchor.id !== TARGET.anchorId) {
    return `找不到源设计锚点 ${TARGET.anchorId}；未写入任何图层。`;
  }
  const page = owningPage(anchor);
  if (!page) return "源设计不在有效的设计页面中；未写入任何图层。";
  await page.loadAsync();
  const alreadyImported = "该页面已存在桌面迭代稿；保留现有设计及编辑，未重复导入。";
  if (hasImport(page)) return alreadyImported;
  const fonts = await loadFonts();
  if (figma.currentPage.id !== page.id) await figma.setCurrentPageAsync(page);
  if (anchor.removed || owningPage(anchor)?.id !== page.id || figma.currentPage.id !== page.id) {
    return "导入期间源设计或当前页面已变化；未写入任何图层。";
  }
  if (hasImport(page)) return alreadyImported;
  const section = buildArea(page, placeBeside(page, anchor), fonts);
  try {
    figma.viewport.scrollAndZoomIntoView([section]);
  } catch {
    // The document write has succeeded even if the viewport cannot move.
  }
  return fonts.hasCjk ? "已添加 4 个可编辑画板，未修改旧稿。"
    : "已添加 4 个可编辑画板；未找到中文字体，请检查中文显示。";
}

run().then((message) => figma.closePlugin(message)).catch((error) => {
  figma.closePlugin(`导入失败：${error?.message || String(error)}`);
});
