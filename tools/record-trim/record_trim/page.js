const items = [];
const list = document.getElementById("list");
const status = document.getElementById("status");
const exportBtn = document.getElementById("export");
const actionNote = document.getElementById("action-note");
const result = document.getElementById("result");
const resultBody = document.getElementById("result-body");
const downloadBtn = document.getElementById("download");
const fileInput = document.getElementById("file-input");
let downloadUrl = "";

document.getElementById("pick").addEventListener("click", () => fileInput.click());
fileInput.addEventListener("change", () => {
  addFiles(fileInput.files);
  fileInput.value = "";
});
document.getElementById("sample").addEventListener("click", loadSample);
exportBtn.addEventListener("click", exportAll);
downloadBtn.addEventListener("click", () => {
  if (!downloadUrl) return;
  const link = document.createElement("a");
  link.href = downloadUrl;
  link.download = downloadBtn.dataset.name || "查阅副本.docx";
  document.body.appendChild(link);
  link.click();
  link.remove();
});

const dropzone = document.getElementById("dropzone");
dropzone.addEventListener("dragover", (event) => {
  event.preventDefault();
  dropzone.classList.add("over");
});
dropzone.addEventListener("dragleave", () => dropzone.classList.remove("over"));
dropzone.addEventListener("drop", (event) => {
  event.preventDefault();
  dropzone.classList.remove("over");
  addFiles(event.dataTransfer.files);
});

function setStatus(message) {
  status.textContent = message || "";
}

function demoBytes() {
  const binary = atob(DEMO_DOCX);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

async function loadSample() {
  setStatus("");
  try {
    const bytes = demoBytes();
    const preview = await RecordTrim.analyze(bytes);
    items.push({
      id: Date.now(),
      name: "示例记录.docx",
      buffer: bytes,
      preview: preview,
      error: "",
      drops: new Set(preview.sections.filter((section) => section.suggestedDrop).map((section) => section.index))
    });
    render();
  } catch (error) {
    setStatus(error.message || "示例无法打开。");
  }
}

const WORD_EXTENSIONS = [".doc", ".docx", ".docm", ".dot", ".dotx", ".dotm", ".rtf", ".wps", ".wpt"];

function extensionOf(name) {
  const lower = String(name || "").toLowerCase();
  const dot = lower.lastIndexOf(".");
  return dot >= 0 ? lower.slice(dot) : "";
}

function outputName(name) {
  const ext = extensionOf(name);
  if (ext === ".docx" || ext === ".docm") return name;
  const dot = String(name).lastIndexOf(".");
  const stem = dot >= 0 ? String(name).slice(0, dot) : String(name);
  return stem + ".docx";
}

function isZip(data) {
  return data.length >= 2 && data[0] === 0x50 && data[1] === 0x4b;
}

function openedFromLocalTool() {
  return location.protocol === "http:" && (location.hostname === "127.0.0.1" || location.hostname === "localhost");
}

function encodeName(text) {
  const bytes = new TextEncoder().encode(text);
  let binary = "";
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

async function convertWithLocalWord(name, buffer) {
  const response = await fetch("/api/doc-to-docx?name=" + encodeName(name), {
    method: "POST",
    body: buffer
  });
  if (!response.ok) {
    throw new Error((await response.text()) || "本机 Word 或 WPS 没有打开这个文件。");
  }
  return new Uint8Array(await response.arrayBuffer());
}

async function addFiles(fileList) {
  setStatus("");
  for (const file of fileList) {
    if (!WORD_EXTENSIONS.includes(extensionOf(file.name))) {
      setStatus(file.name + " 请用 Word 或 WPS 打开。能打开的话，另存为 docx 后再拖进来。");
      continue;
    }
    if (file.name.includes("_查阅")) {
      setStatus(file.name + " 已是查阅副本。请选择带签名页的原文件。");
      continue;
    }
    if (file.name.startsWith("~$")) {
      setStatus(file.name + " 是临时文件。请先关闭 Word 再选择正式文件。");
      continue;
    }
    if (file.size > 80 * 1024 * 1024) {
      setStatus(file.name + " 超过 80 MB，请分开处理。");
      continue;
    }
    let name = file.name;
    let buffer = new Uint8Array(await file.arrayBuffer());
    if (buffer.length < 64) {
      setStatus(name + " 几乎是空的。请先从爱数下载到电脑，用 Word 或 WPS 打开后再拖进来。");
      continue;
    }
    if (isZip(buffer)) {
      await addItem(outputName(name), buffer);
      const added = items[items.length - 1];
      if (!added || !added.error || !openedFromLocalTool()) continue;
      items.pop();
      render();
    }
    if (!openedFromLocalTool()) {
      setStatus(name + " 需要本机 Word 或 WPS 打开。请双击「记录查阅副本.bat」，再把这个文件拖进来。文件只在这台电脑上处理。");
      continue;
    }
    setStatus("正在用本机 Word 或 WPS 打开「" + name + "」。第一次会慢一些，程序窗口可能会弹出来。请等它自己关掉，不要关闭黑色窗口。文件不会传到外网。");
    try {
      buffer = await convertWithLocalWord(name, buffer);
      name = outputName(name);
    } catch (error) {
      const message = (error && error.message) || "";
      if (!message || /failed to fetch|networkerror|load failed/i.test(message)) {
        setStatus("转换中断了。请确认黑色窗口还开着。Word 或 WPS 如果弹出了提示，先点确定，再把文件拖一次。这份文件没有传到外网。");
      } else {
        setStatus(message);
      }
      continue;
    }
    setStatus("");
    await addItem(name, buffer);
  }
}

async function addItem(name, buffer) {
  try {
    const preview = await RecordTrim.analyze(buffer);
    items.push({
      id: Date.now() + Math.random(),
      name: name,
      buffer: buffer,
      preview: preview,
      error: "",
      drops: new Set(preview.sections.filter((section) => section.suggestedDrop).map((section) => section.index))
    });
  } catch (error) {
    items.push({ id: Date.now() + Math.random(), name: name, buffer: buffer, preview: null, error: error.message || "无法读取", drops: new Set() });
  }
  render();
}

function render() {
  list.replaceChildren();
  items.forEach((item) => list.appendChild(renderItem(item)));
  refreshNotes();
}

function renderItem(item) {
  const card = document.createElement("article");
  card.className = "file";
  const head = document.createElement("div");
  head.className = "file-head";
  const title = document.createElement("div");
  title.className = "file-name";
  title.textContent = item.name;
  const remove = document.createElement("button");
  remove.type = "button";
  remove.className = "secondary";
  remove.textContent = "移除";
  remove.addEventListener("click", () => {
    const index = items.indexOf(item);
    if (index >= 0) items.splice(index, 1);
    render();
  });
  head.append(title, remove);
  card.appendChild(head);
  if (item.error) {
    const error = document.createElement("p");
    error.className = "error";
    error.textContent = item.error;
    card.appendChild(error);
    return card;
  }
  (item.preview.warnings || []).forEach((warning) => {
    const note = document.createElement("p");
    note.className = "warn";
    note.textContent = warning;
    card.appendChild(note);
  });
  item.preview.sections.forEach((section) => {
    const box = document.createElement("div");
    const checked = item.drops.has(section.index);
    box.className = "section " + (checked ? "drop" : "keep");
    const label = document.createElement("label");
    label.className = "check";
    const input = document.createElement("input");
    input.type = "checkbox";
    input.checked = checked;
    const caption = document.createElement("span");
    caption.textContent = "去掉第 " + section.index + " 节";
    label.append(input, caption);
    input.addEventListener("change", () => {
      if (input.checked) item.drops.add(section.index);
      else item.drops.delete(section.index);
      box.className = "section " + (input.checked ? "drop" : "keep");
      refreshNotes();
    });
    box.appendChild(label);
    box.appendChild(line("开头：" + section.textPreview));
    box.appendChild(headerLine("页眉：", section.headerPreview, section.headerFrom));
    if (section.firstHeaderPreview) box.appendChild(line("首页不同的页眉：" + section.firstHeaderPreview));
    box.appendChild(headerLine("页脚：", section.footerPreview, section.footerFrom));
    const start = section.pageStart === null || section.pageStart === undefined ? "接上一节" : String(section.pageStart);
    box.appendChild(line("起始页码：" + start));
    card.appendChild(box);
  });
  const live = document.createElement("p");
  live.className = "warn";
  live.hidden = true;
  card.appendChild(live);
  item.liveNote = live;
  return card;
}

function line(text) {
  const paragraph = document.createElement("p");
  paragraph.className = "meta";
  paragraph.textContent = text;
  return paragraph;
}

function headerLine(label, preview, from) {
  const paragraph = document.createElement("p");
  paragraph.className = "meta" + (from && from !== "本节" ? " inherit" : "");
  paragraph.textContent = from && from !== "本节" ? label + preview + "（沿用" + from + "）" : label + preview;
  return paragraph;
}

function refreshNotes() {
  const ready = items.filter((item) => item.preview && !item.error);
  exportBtn.disabled = ready.length === 0;
  exportBtn.textContent = ready.length > 1 ? "生成 " + ready.length + " 个查阅副本并打包" : "生成查阅副本";
  actionNote.textContent = ready.map((item) => {
    const drop = [...item.drops].sort((a, b) => a - b);
    const keep = item.preview.sections.map((section) => section.index).filter((index) => !item.drops.has(index));
    return item.name + "：去掉第 " + (drop.join("、") || "（无）") + " 节，保留第 " + (keep.join("、") || "（无）") + " 节";
  }).join("；");
  items.forEach((item) => updateLiveNote(item));
}

function updateLiveNote(item) {
  if (!item.liveNote || !item.preview) return;
  const kept = item.preview.sections.filter((section) => !item.drops.has(section.index));
  const first = kept[0];
  const droppedBefore = first && item.preview.sections.some((section) => section.index < first.index && item.drops.has(section.index));
  if (droppedBefore && (first.pageStart === null || first.pageStart === undefined)) {
    item.liveNote.hidden = false;
    item.liveNote.textContent = "保留下来的第一节没有单独设置起始页码。去掉前面的节后，打开文件时页码通常会从 1 开始。若必须维持现在的页码，请先在原文件里设置起始页码。";
  } else {
    item.liveNote.hidden = true;
    item.liveNote.textContent = "";
  }
}

async function exportAll() {
  const ready = items.filter((item) => item.preview && !item.error);
  if (!ready.length) return;
  for (const item of ready) {
    const keep = item.preview.sections.filter((section) => !item.drops.has(section.index));
    if (item.drops.size === 0) {
      setStatus(item.name + " 没有勾选要去掉的节。");
      return;
    }
    if (keep.length === 0) {
      setStatus(item.name + " 不能把所有节都去掉。");
      return;
    }
  }
  exportBtn.disabled = true;
  setStatus("");
  result.hidden = true;
  try {
    if (ready.length === 1) await exportOne(ready[0]);
    else await exportMany(ready);
  } catch (error) {
    setStatus(error.message || "生成失败。");
  } finally {
    exportBtn.disabled = false;
  }
}

async function exportOne(item) {
  const produced = await RecordTrim.transform(item.buffer, [...item.drops]);
  const name = RecordTrim.copyName(item.name);
  const blob = new Blob([produced.data], { type: "application/vnd.openxmlformats-officedocument.wordprocessingml.document" });
  showResult({
    warnings: produced.warnings,
    kept: produced.kept,
    removed: produced.removed,
    outputName: name
  }, blob, name);
}

async function exportMany(ready) {
  const zip = new JSZip();
  const used = new Set();
  const files = [];
  for (const item of ready) {
    try {
      const output = uniqueName(item.name, used);
      const produced = await RecordTrim.transform(item.buffer, [...item.drops]);
      zip.file(output, produced.data);
      files.push({
        ok: true,
        source: item.name,
        output: output,
        warnings: produced.warnings,
        kept: produced.kept,
        removed: produced.removed
      });
    } catch (error) {
      files.push({ ok: false, source: item.name, error: error.message || "无法处理" });
    }
  }
  if (!files.some((file) => file.ok)) throw new Error("没有生成任何查阅副本。");
  zip.file("处理记录.txt", batchLog(files));
  const blob = await zip.generateAsync({ type: "blob", compression: "DEFLATE" });
  showResult({ files: files }, blob, "查阅副本.zip");
}

function uniqueName(filename, used) {
  let name = RecordTrim.copyName(filename);
  if (!used.has(name)) {
    used.add(name);
    return name;
  }
  const dot = name.lastIndexOf(".");
  const stem = name.slice(0, dot);
  const suffix = name.slice(dot);
  for (let number = 2; number < 100; number++) {
    const candidate = stem + "(" + number + ")" + suffix;
    if (!used.has(candidate)) {
      used.add(candidate);
      return candidate;
    }
  }
  throw new Error("同名文件太多，请分批处理。");
}

function batchLog(files) {
  const lines = ["记录查阅副本处理记录", ""];
  files.forEach((file) => {
    lines.push(file.source);
    if (!file.ok) {
      lines.push("  未处理：" + file.error);
      lines.push("");
      return;
    }
    lines.push("  去掉：" + file.removed.map((item) => "第" + item.index + "节（" + item.textPreview + "）").join("、"));
    file.kept.forEach((item) => {
      const start = item.pageStart == null ? "接上一节" : String(item.pageStart);
      lines.push("  保留第" + item.index + "节：页眉「" + item.headerPreview + "」（" + (item.headerFrom || "无") + "），页脚「" + item.footerPreview + "」（" + (item.footerFrom || "无") + "），起始页码 " + start);
    });
    (file.warnings || []).forEach((warning) => lines.push("  注意：" + warning));
    lines.push("  输出：" + file.output);
    lines.push("");
  });
  return lines.join("\n");
}

function showResult(report, blob, filename) {
  result.hidden = false;
  resultBody.replaceChildren();
  if (downloadUrl) URL.revokeObjectURL(downloadUrl);
  downloadUrl = URL.createObjectURL(blob);
  downloadBtn.hidden = false;
  downloadBtn.dataset.name = filename;
  downloadBtn.textContent = "下载 " + filename;
  if (report && report.files) {
    const listEl = document.createElement("ul");
    report.files.forEach((file) => {
      const item = document.createElement("li");
      item.textContent = file.ok
        ? file.source + " 已生成 " + file.output + "。" + (file.kept || []).map((section) => "第" + section.index + "节页眉「" + section.headerPreview + "」").join("，")
        : file.source + " 未处理：" + file.error;
      listEl.appendChild(item);
    });
    resultBody.appendChild(listEl);
  } else if (report) {
    const paragraph = document.createElement("p");
    const removed = (report.removed || []).map((section) => "第" + section.index + "节").join("、");
    const kept = (report.kept || []).map((section) => "第" + section.index + "节页眉「" + section.headerPreview + "」，页脚「" + section.footerPreview + "」").join("；");
    paragraph.textContent = "已去掉" + removed + "。保留" + kept + "。原文件没有被修改。";
    resultBody.appendChild(paragraph);
    (report.warnings || []).forEach((warning) => {
      const note = document.createElement("p");
      note.className = "warn";
      note.textContent = warning;
      resultBody.appendChild(note);
    });
  }
  const tail = document.createElement("p");
  tail.className = "muted";
  tail.textContent = "请把下载的文件上传到爱数。查阅副本不能代替带签名页的受控记录。";
  resultBody.appendChild(tail);
  result.scrollIntoView({ block: "start" });
}
