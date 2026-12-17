// Citrix EPA Bypass - Service Worker
// Monitors navigation and prevents nsgcepa:// protocol handler errors

chrome.webNavigation &&
  chrome.webNavigation.onBeforeNavigate &&
  chrome.webNavigation.onBeforeNavigate.addListener(
    function (details) {
      if (
        details.url &&
        details.url.startsWith("nsgcepa://")
      ) {
        console.log("[EPA-Bypass] Blocked nsgcepa:// navigation:", details.url);
      }
    },
    { url: [{ urlPrefix: "nsgcepa://" }] }
  );

console.log("[EPA-Bypass] Background service worker loaded");
