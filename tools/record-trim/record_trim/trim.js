/*
把记录的首页和末页按分节去掉，并保持中间各节原来的页眉、页脚和页码。
在浏览器里运行，不依赖安装软件，也不访问网络。
Word / WPS 删除分节符时，前面的正文会改用后面那一节的页眉页脚。
这里不删除分节符，而是另存只保留选中节的文件，并把实际显示的页眉页脚写到这些节自己身上。
*/
(function (root) {
  var W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
  var R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
  var OLE = [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1];

  function fail(message) {
    throw new Error(message);
  }

  function elements(node) {
    var out = [];
    var list = node.childNodes || [];
    for (var i = 0; i < list.length; i++) {
      if (list[i].nodeType === 1) out.push(list[i]);
    }
    return out;
  }

  function walk(node, visit) {
    visit(node);
    var kids = elements(node);
    for (var i = 0; i < kids.length; i++) walk(kids[i], visit);
  }

  function isEl(node, ns, local) {
    return !!node && node.nodeType === 1 && node.namespaceURI === ns && node.localName === local;
  }

  function directChild(node, ns, local) {
    var kids = elements(node);
    for (var i = 0; i < kids.length; i++) {
      if (isEl(kids[i], ns, local)) return kids[i];
    }
    return null;
  }

  function descendants(node, ns, local) {
    var out = [];
    walk(node, function (current) {
      if (current !== node && isEl(current, ns, local)) out.push(current);
    });
    return out;
  }

  function attr(node, ns, local) {
    if (!node || !node.getAttributeNS) return "";
    var value = node.getAttributeNS(ns, local);
    return value == null ? "" : value;
  }

  function elementOn(node) {
    if (!node) return false;
    var value = attr(node, W, "val");
    if (!value) return true;
    return ["0", "false", "off", "none"].indexOf(value.toLowerCase()) === -1;
  }

  function parseXml(bytes) {
    var text = new TextDecoder("utf-8").decode(bytes).replace(/^\uFEFF/, "");
    var doc;
    try {
      doc = new DOMParser().parseFromString(text, "application/xml");
    } catch (error) {
      fail("文件里的 XML 无法读取。");
    }
    if (!doc || !doc.documentElement || doc.getElementsByTagName("parsererror").length) {
      fail("文件里的 XML 无法读取。");
    }
    return doc;
  }

  function serialize(doc) {
    var xml = new XMLSerializer().serializeToString(doc.documentElement || doc);
    xml = xml.replace(/^\uFEFF?<\?xml[^?]*\?>\s*/i, "");
    return "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + xml;
  }

  function bytesOf(text) {
    return new TextEncoder().encode(text);
  }

  function safeName(name) {
    if (!name || name.charAt(0) === "/" || name.indexOf("\\") !== -1) return false;
    var parts = name.split("/");
    for (var i = 0; i < parts.length; i++) {
      if (parts[i] === "..") return false;
    }
    return true;
  }

  function normalizeTarget(base, target) {
    if (target.charAt(0) === "/") return target.replace(/^\/+/, "");
    var parts = base.split("/");
    var extra = target.split("/");
    for (var i = 0; i < extra.length; i++) {
      if (!extra[i] || extra[i] === ".") continue;
      if (extra[i] === "..") parts.pop();
      else parts.push(extra[i]);
    }
    return parts.join("/");
  }

  function xmlAttr(value) {
    return String(value).replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/</g, "&lt;");
  }

  function copyName(filename) {
    var name = String(filename || "").split(/[/\\]/).pop();
    if (!name || name === "." || name === "..") fail("文件名不正确。");
    if (name.indexOf("~$") === 0) fail("这是 Word 正在使用的临时文件。请先关闭文档，再选择正式文件。");
    var dot = name.lastIndexOf(".");
    var suffix = dot >= 0 ? name.slice(dot) : "";
    var stem = dot >= 0 ? name.slice(0, dot) : name;
    var lowerSuffix = suffix.toLowerCase();
    if (lowerSuffix === ".doc") return stem + "_查阅.docx";
    if (lowerSuffix !== ".docx" && lowerSuffix !== ".docm") {
      fail("请选择 Word 的 .doc 或 .docx 文件。");
    }
    if (stem.slice(-3) === "_查阅") fail("这是已经生成的查阅副本。请选择带签名页和变更页的原文件。");
    return stem + "_查阅" + suffix;
  }

  function looksLikeOle(data) {
    if (!data || data.length < 8) return false;
    for (var i = 0; i < OLE.length; i++) if (data[i] !== OLE[i]) return false;
    return true;
  }

  async function readParts(data) {
    if (looksLikeOle(data)) fail("这是旧版 .doc 文件。请双击「记录查阅副本.bat」，由本机 Word 或 WPS 转换。直接打开网页时，请先另存为 .docx。");
    var zip;
    try {
      zip = await root.JSZip.loadAsync(data);
    } catch (error) {
      fail("无法打开文件。请确认它是没有加密的 docx。");
    }
    var parts = {};
    var names = Object.keys(zip.files);
    for (var i = 0; i < names.length; i++) {
      var file = zip.files[names[i]];
      if (file.dir || !safeName(names[i])) continue;
      parts[names[i]] = await file.async("uint8array");
    }
    return parts;
  }

  async function saveParts(parts) {
    var zip = new root.JSZip();
    var names = Object.keys(parts).sort(function (a, b) {
      if (a === "[Content_Types].xml") return -1;
      if (b === "[Content_Types].xml") return 1;
      return a < b ? -1 : a > b ? 1 : 0;
    });
    for (var i = 0; i < names.length; i++) zip.file(names[i], parts[names[i]]);
    return zip.generateAsync({ type: "uint8array", compression: "DEFLATE" });
  }

  function rejectProtection(settingsBytes) {
    if (!settingsBytes) return;
    var rootNode = parseXml(settingsBytes).documentElement;
    var protection = directChild(rootNode, W, "documentProtection");
    if (!protection) return;
    var enforcement = attr(protection, W, "enforcement");
    if (enforcement && ["0", "false", "off"].indexOf(enforcement.toLowerCase()) === -1) {
      fail("文档有编辑保护。请先在 Word 或 WPS 里解除保护，再生成查阅副本。");
    }
  }

  function evenAndOdd(settingsBytes) {
    if (!settingsBytes) return false;
    var rootNode = parseXml(settingsBytes).documentElement;
    return elementOn(directChild(rootNode, W, "evenAndOddHeaders"));
  }

  function embeddedSect(node) {
    if (!isEl(node, W, "p")) return null;
    var properties = directChild(node, W, "pPr");
    if (!properties) return null;
    return directChild(properties, W, "sectPr");
  }

  function splitSections(body) {
    var sections = [];
    var current = [];
    var kids = elements(body);
    for (var i = 0; i < kids.length; i++) {
      var child = kids[i];
      if (isEl(child, W, "sectPr")) {
        sections.push({ index: sections.length + 1, blocks: current, sectPr: child.cloneNode(true), embedded: false });
        current = [];
        continue;
      }
      var cloned = child.cloneNode(true);
      current.push(cloned);
      var embedded = embeddedSect(cloned);
      if (embedded) {
        sections.push({ index: sections.length + 1, blocks: current, sectPr: embedded, embedded: true });
        current = [];
      }
    }
    if (current.length) {
      if (!sections.length) {
        sections.push({
          index: 1,
          blocks: current,
          sectPr: body.ownerDocument.createElementNS(W, "w:sectPr"),
          embedded: false
        });
      } else {
        sections[sections.length - 1].blocks = sections[sections.length - 1].blocks.concat(current);
      }
    }
    var found = descendants(body, W, "sectPr");
    if (!(found.length === 0 && sections.length === 1) && found.length !== sections.length) {
      fail("这份文件的分节符不在正文段落上，可能在文本框、内容控件或未接受的修订里。请在 Word 里接受修订，并把首页、正文、末页改成普通的“下一页”分节符后再试。");
    }
    if (!sections.length) fail("文件里没有可处理的正文。");
    return sections;
  }

  function refMap(sect) {
    var found = {};
    var kids = elements(sect);
    for (var i = 0; i < kids.length; i++) {
      var kind = null;
      if (isEl(kids[i], W, "headerReference")) kind = "header";
      if (isEl(kids[i], W, "footerReference")) kind = "footer";
      if (!kind) continue;
      var refType = attr(kids[i], W, "type") || "default";
      var rid = attr(kids[i], R, "id");
      if (rid) found[kind + ":" + refType] = rid;
    }
    return found;
  }

  function sourceLabel(maps, index, kind, refType) {
    var key = kind + ":" + refType;
    if (maps[index][key]) return ["本节", maps[index][key]];
    for (var earlier = index - 1; earlier >= 0; earlier--) {
      if (maps[earlier][key]) return ["第" + (earlier + 1) + "节", maps[earlier][key]];
    }
    return ["", ""];
  }

  function markedText(node, notePageField) {
    var chunks = [];
    var hasPage = false;
    walk(node, function (current) {
      if (!isEl(current, W, "t") && !(notePageField && isEl(current, W, "instrText"))) return;
      var parent = current;
      var deleted = false;
      while (parent) {
        if (isEl(parent, W, "del")) deleted = true;
        parent = parent.parentNode;
      }
      if (deleted) return;
      var text = current.textContent || "";
      if (isEl(current, W, "instrText") && text.toUpperCase().indexOf("PAGE") !== -1) hasPage = true;
      if (isEl(current, W, "t") && text) chunks.push(text);
    });
    var combined = chunks.join("").replace(/\s+/g, " ").trim();
    if (notePageField && hasPage) combined = (combined + "（含页码域）").trim();
    return combined;
  }

  function parseRels(bytes) {
    var rootNode = parseXml(bytes).documentElement;
    var rels = [];
    var kids = elements(rootNode);
    for (var i = 0; i < kids.length; i++) {
      if (kids[i].localName !== "Relationship") continue;
      rels.push({
        id: kids[i].getAttribute("Id") || "",
        type: kids[i].getAttribute("Type") || "",
        target: kids[i].getAttribute("Target") || "",
        mode: kids[i].getAttribute("TargetMode") || ""
      });
    }
    return rels;
  }

  function targetFor(rels, rid) {
    for (var i = 0; i < rels.length; i++) {
      if (rels[i].id === rid) return normalizeTarget("word", rels[i].target);
    }
    return "";
  }

  function partPreview(parts, rels, rid) {
    if (!rid) return "（无）";
    var target = targetFor(rels, rid);
    var blob = parts[target];
    if (!blob) return "（找不到页眉或页脚）";
    var text = markedText(parseXml(blob).documentElement, true) || "（空白）";
    if (text.length > 80) return text.slice(0, 80) + "…";
    return text;
  }

  function blocksPreview(blocks) {
    var text = blocks.map(function (block) { return markedText(block, false); }).join("").replace(/\s+/g, " ").trim();
    if (!text) return "（这一节没有正文文字）";
    if (text.length > 40) return text.slice(0, 40) + "…";
    return text;
  }

  function pageStart(sect) {
    var numbering = directChild(sect, W, "pgNumType");
    if (!numbering) return null;
    var start = attr(numbering, W, "start");
    if (start && /^[0-9]+$/.test(start)) return parseInt(start, 10);
    return null;
  }

  function buildAnalysis(sections, rels, parts, body) {
    var maps = sections.map(function (section) { return refMap(section.sectPr); });
    var views = [];
    for (var i = 0; i < sections.length; i++) {
      var header = sourceLabel(maps, i, "header", "default");
      var footer = sourceLabel(maps, i, "footer", "default");
      var firstText = "";
      if (elementOn(directChild(sections[i].sectPr, W, "titlePg"))) {
        var first = sourceLabel(maps, i, "header", "first");
        firstText = partPreview(parts, rels, first[1]);
      }
      views.push({
        index: sections[i].index,
        textPreview: blocksPreview(sections[i].blocks),
        headerPreview: partPreview(parts, rels, header[1]),
        headerFrom: header[0],
        footerPreview: partPreview(parts, rels, footer[1]),
        footerFrom: footer[0],
        firstHeaderPreview: firstText,
        pageStart: pageStart(sections[i].sectPr),
        suggestedDrop: sections.length >= 3 && (sections[i].index === 1 || sections[i].index === sections.length)
      });
    }
    var warnings = [];
    if (sections.length < 3) {
      warnings.push("这份文件只有 " + sections.length + " 个分节，少于首页、正文、末页各一节的常见结构。请看每一节开头的文字，手动勾选要去掉的节。批量处理会跳过这种文件。");
    }
    if (descendants(body, W, "ins").length || descendants(body, W, "del").length) {
      warnings.push("文件里还有未处理的修订。建议先在 Word 里接受或拒绝修订，再生成查阅副本。");
    }
    return { sectionCount: sections.length, warnings: warnings, sections: views, maps: maps };
  }

  function numberingWarning(sections, drop) {
    var kept = sections.filter(function (section) { return drop.indexOf(section.index) === -1; });
    if (!kept.length) return "";
    var first = kept[0];
    var droppedBefore = sections.some(function (section) {
      return section.index < first.index && drop.indexOf(section.index) !== -1;
    });
    if (droppedBefore && first.pageStart == null) {
      return "保留下来的第一节没有单独设置起始页码。去掉它前面的节以后，用 Word 或 WPS 打开时，这一节的页码通常会从 1 开始。如果必须维持现在看到的页码数字，请先在原文件里给这一节设置起始页码，再生成查阅副本。";
    }
    return "";
  }

  function inheritNotes(sections, drop) {
    var notes = [];
    sections.forEach(function (section) {
      if (drop.indexOf(section.index) !== -1) return;
      if (section.headerFrom && section.headerFrom !== "本节") {
        notes.push("第" + section.index + "节的页眉沿用" + section.headerFrom + "，内容是「" + section.headerPreview + "」。查阅副本会继续用这个页眉。");
      }
      if (section.footerFrom && section.footerFrom !== "本节") {
        notes.push("第" + section.index + "节的页脚沿用" + section.footerFrom + "，内容是「" + section.footerPreview + "」。查阅副本会继续用这个页脚。");
      }
    });
    return notes;
  }

  function ensureRef(sect, kind, refType, rid) {
    var tag = kind === "header" ? "headerReference" : "footerReference";
    var kids = elements(sect);
    for (var i = 0; i < kids.length; i++) {
      if (isEl(kids[i], W, tag) && (attr(kids[i], W, "type") || "default") === refType) return;
    }
    var created = sect.ownerDocument.createElementNS(W, "w:" + tag);
    created.setAttributeNS(W, "w:type", refType);
    created.setAttributeNS(R, "r:id", rid);
    var before = null;
    for (var j = 0; j < kids.length; j++) {
      if (kids[j].localName !== "headerReference" && kids[j].localName !== "footerReference") {
        before = kids[j];
        break;
      }
    }
    sect.insertBefore(created, before);
  }

  function materialize(sections, drop, oddEven, maps) {
    sections.forEach(function (section, index) {
      if (drop.indexOf(section.index) !== -1) return;
      ["header", "footer"].forEach(function (kind) {
        inherit(section.sectPr, maps, index, kind, "default");
        if (oddEven) inherit(section.sectPr, maps, index, kind, "even");
        if (elementOn(directChild(section.sectPr, W, "titlePg"))) inherit(section.sectPr, maps, index, kind, "first");
      });
    });
  }

  function inherit(sect, maps, index, kind, refType) {
    var key = kind + ":" + refType;
    if (maps[index][key]) return;
    var rid = "";
    for (var earlier = index - 1; earlier >= 0; earlier--) {
      if (maps[earlier][key]) {
        rid = maps[earlier][key];
        break;
      }
    }
    if (rid) ensureRef(sect, kind, refType, rid);
  }

  function emptyParagraph(node) {
    if (!isEl(node, W, "p")) return false;
    var kids = elements(node);
    for (var i = 0; i < kids.length; i++) {
      if (isEl(kids[i], W, "pPr")) {
        if (elements(kids[i]).length) return false;
      } else return false;
    }
    return true;
  }

  function detachSect(blocks, sect) {
    var parent = sect.parentNode;
    if (!parent) fail("无法整理中间记录的分节，已停止。原文件未改。");
    parent.removeChild(sect);
    if (isEl(parent, W, "pPr") && !elements(parent).length && parent.parentNode) parent.parentNode.removeChild(parent);
    return blocks.filter(function (block) { return !emptyParagraph(block); });
  }

  function rebuildBody(body, sections, drop) {
    var kept = sections.filter(function (section) { return drop.indexOf(section.index) === -1; });
    var blocks = [];
    var finalSect = null;
    for (var i = 0; i < kept.length; i++) {
      var last = i === kept.length - 1;
      if (last) {
        if (kept[i].embedded) kept[i].blocks = detachSect(kept[i].blocks, kept[i].sectPr);
        blocks = blocks.concat(kept[i].blocks);
        finalSect = kept[i].sectPr;
      } else {
        if (!kept[i].embedded) fail("分节结构异常，已停止。原文件未改。");
        blocks = blocks.concat(kept[i].blocks);
      }
    }
    if (!finalSect) fail("没有可保留的正文。");
    while (body.firstChild) body.removeChild(body.firstChild);
    for (var j = 0; j < blocks.length; j++) body.appendChild(blocks[j]);
    body.appendChild(finalSect);
  }

  function referencedRids(rootNode) {
    var found = {};
    walk(rootNode, function (node) {
      if (!node.attributes) return;
      for (var i = 0; i < node.attributes.length; i++) {
        var item = node.attributes[i];
        if (item.namespaceURI === R && item.value) found[item.value] = true;
      }
    });
    return found;
  }

  function serializeRels(rels) {
    var rows = [
      "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>",
      "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
    ];
    rels.forEach(function (rel) {
      var mode = rel.mode ? " TargetMode=\"" + xmlAttr(rel.mode) + "\"" : "";
      rows.push("<Relationship Id=\"" + xmlAttr(rel.id) + "\" Type=\"" + xmlAttr(rel.type) + "\" Target=\"" + xmlAttr(rel.target) + "\"" + mode + "/>");
    });
    rows.push("</Relationships>");
    return rows.join("\n");
  }

  function stripOverrides(xmlBytes, removed) {
    var rootNode = parseXml(xmlBytes).documentElement;
    var defaults = [];
    var overrides = [];
    elements(rootNode).forEach(function (node) {
      if (node.localName === "Default") defaults.push([node.getAttribute("Extension") || "", node.getAttribute("ContentType") || ""]);
      if (node.localName === "Override") {
        var part = node.getAttribute("PartName") || "";
        if (removed[part.replace(/^\/+/, "")]) return;
        overrides.push([part, node.getAttribute("ContentType") || ""]);
      }
    });
    var rows = [
      "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>",
      "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
    ];
    defaults.forEach(function (item) {
      rows.push("<Default Extension=\"" + xmlAttr(item[0]) + "\" ContentType=\"" + xmlAttr(item[1]) + "\"/>");
    });
    overrides.forEach(function (item) {
      rows.push("<Override PartName=\"" + xmlAttr(item[0]) + "\" ContentType=\"" + xmlAttr(item[1]) + "\"/>");
    });
    rows.push("</Types>");
    return bytesOf(rows.join("\n"));
  }

  function dropUnusedHeaders(parts, documentRoot) {
    var rels = parseRels(parts["word/_rels/document.xml.rels"]);
    var used = referencedRids(documentRoot);
    var kept = [];
    var removed = {};
    rels.forEach(function (rel) {
      var kind = rel.type.split("/").pop();
      if ((kind === "header" || kind === "footer") && !used[rel.id]) {
        removed[normalizeTarget("word", rel.target)] = true;
        return;
      }
      kept.push(rel);
    });
    parts["word/_rels/document.xml.rels"] = bytesOf(serializeRels(kept));
    Object.keys(removed).forEach(function (target) {
      delete parts[target];
      var slash = target.lastIndexOf("/");
      var dir = slash >= 0 ? target.slice(0, slash) : "";
      var base = slash >= 0 ? target.slice(slash + 1) : target;
      delete parts[dir + "/_rels/" + base + ".rels"];
    });
    if (Object.keys(removed).length && parts["[Content_Types].xml"]) {
      parts["[Content_Types].xml"] = stripOverrides(parts["[Content_Types].xml"], removed);
    }
  }

  function enableUpdateFields(settingsBytes) {
    var doc = parseXml(settingsBytes);
    var rootNode = doc.documentElement;
    var existing = directChild(rootNode, W, "updateFields");
    if (!existing) {
      existing = doc.createElementNS(W, "w:updateFields");
      rootNode.insertBefore(existing, rootNode.firstChild);
    }
    existing.setAttributeNS(W, "w:val", "true");
    return bytesOf(serialize(doc));
  }

  async function loadPackage(data) {
    var parts = await readParts(data);
    if (!parts["word/document.xml"]) fail("文件里没有正文，无法处理。请确认它是 Word 的 docx。");
    if (!parts["word/_rels/document.xml.rels"]) fail("文件缺少关系部件，无法可靠处理页眉页脚。");
    rejectProtection(parts["word/settings.xml"]);
    var doc = parseXml(parts["word/document.xml"]);
    var body = directChild(doc.documentElement, W, "body");
    if (!body) fail("文件里没有正文，无法处理。");
    var sections = splitSections(body);
    var rels = parseRels(parts["word/_rels/document.xml.rels"]);
    var analysis = buildAnalysis(sections, rels, parts, body);
    return {
      parts: parts,
      doc: doc,
      body: body,
      sections: sections,
      analysis: analysis,
      evenAndOdd: evenAndOdd(parts["word/settings.xml"])
    };
  }

  function publicAnalysis(analysis) {
    return {
      sectionCount: analysis.sectionCount,
      warnings: analysis.warnings.slice(),
      sections: analysis.sections.map(function (section) {
        return {
          index: section.index,
          textPreview: section.textPreview,
          headerPreview: section.headerPreview,
          headerFrom: section.headerFrom,
          footerPreview: section.footerPreview,
          footerFrom: section.footerFrom,
          firstHeaderPreview: section.firstHeaderPreview,
          pageStart: section.pageStart,
          suggestedDrop: section.suggestedDrop
        };
      })
    };
  }

  async function analyze(data) {
    var pack = await loadPackage(data);
    return publicAnalysis(pack.analysis);
  }

  async function transform(data, dropList) {
    var pack = await loadPackage(data);
    var chosen = dropList == null
      ? pack.analysis.sections.filter(function (section) { return section.suggestedDrop; }).map(function (section) { return section.index; })
      : dropList.slice();
    if (!chosen.length) fail("没有选择要去掉的节。分节少于 3 个时，请按预览手动指定首页和末页。");
    var indexes = {};
    pack.sections.forEach(function (section) { indexes[section.index] = true; });
    var unknown = chosen.filter(function (index) { return !indexes[index]; });
    if (unknown.length) fail("没有第 " + unknown.slice().sort(function (a, b) { return a - b; }).join("、") + " 节。");
    var kept = Object.keys(indexes).map(Number).filter(function (index) { return chosen.indexOf(index) === -1; });
    if (!kept.length) fail("不能把所有节都去掉。");
    var warnings = pack.analysis.warnings.filter(function (item) { return item.indexOf("这份文件只有") !== 0; });
    var numbering = numberingWarning(pack.analysis.sections, chosen);
    if (numbering) warnings.push(numbering);
    inheritNotes(pack.analysis.sections, chosen).forEach(function (note) { warnings.push(note); });
    materialize(pack.sections, chosen, pack.evenAndOdd, pack.analysis.maps);
    rebuildBody(pack.body, pack.sections, chosen);
    pack.parts["word/document.xml"] = bytesOf(serialize(pack.doc));
    dropUnusedHeaders(pack.parts, pack.doc.documentElement);
    if (pack.parts["word/settings.xml"]) pack.parts["word/settings.xml"] = enableUpdateFields(pack.parts["word/settings.xml"]);
    var byIndex = {};
    pack.analysis.sections.forEach(function (section) { byIndex[section.index] = section; });
    return {
      data: await saveParts(pack.parts),
      warnings: warnings,
      kept: kept.sort(function (a, b) { return a - b; }).map(function (index) { return byIndex[index]; }),
      removed: chosen.slice().sort(function (a, b) { return a - b; }).map(function (index) { return byIndex[index]; })
    };
  }

  root.RecordTrim = { analyze: analyze, transform: transform, copyName: copyName };
})(typeof globalThis !== "undefined" ? globalThis : window);
