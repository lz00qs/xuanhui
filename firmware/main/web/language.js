"use strict";

// The browser preference is local. Changing the advertised accessory name is
// a separate, authenticated operation in the HomeKit settings.
let language = /^zh\b/i.test(navigator.language) ? "zh" : "en";
try {
    const saved = localStorage.getItem("xh-language");
    if (saved === "zh" || saved === "en") language = saved;
} catch {} // Private browsing can disable persistent storage.

if (/^#(zh|en)$/.test(location.hash)) language = location.hash.slice(1);

function tr(zh, en) { return language === "zh" ? zh : en; }

document.documentElement.lang = tr("zh-CN", "en");
document.title = tr("玄晖控制台", "XuanHui Console");
const languageButton = document.getElementById("language");
languageButton.textContent = tr("English", "中文");
languageButton.lang = tr("en", "zh-CN");
languageButton.onclick = () => {
    const next = tr("en", "zh");
    try {
        localStorage.setItem("xh-language", next);
        if (location.hash) history.replaceState(null, "", location.pathname + location.search);
    } catch {
        location.hash = next;
    }
    location.reload();
};
const loadingCard = document.getElementById("card");
loadingCard.setAttribute("aria-label", document.title);
loadingCard.querySelector("[role=status]").textContent = tr("正在读取设备状态…", "Checking device status…");
