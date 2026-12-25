// Veylit only runs on a Mac. Loaded in <head>, before anything is drawn, so a phone,
// tablet, Windows, Chromebook or Linux visitor never sees a download button: they get
// a line saying to open the site on a Mac. A device we can't recognise keeps the button.
(function () {
  var ua = navigator.userAgent || "";
  var plat = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "";
  var ipad = /iPad/.test(ua) || (/Mac/.test(plat) && navigator.maxTouchPoints > 1); // iPads say they're Macs
  if (ipad || /iPhone|iPod|Android|Windows|CrOS|Linux/i.test(ua) || /Win|Linux|Android/i.test(plat))
    document.documentElement.classList.add("notmac");
})();
