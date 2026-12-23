// The Ops Brain mount permits same-origin scripts and blocks inline handlers.
var dartPdfJsBaseUrl = new URL("vendor/pdfjs/", document.baseURI).href;
document.addEventListener('contextmenu', (event) => event.preventDefault());

(() => {
  const startup = document.getElementById('bugman-startup');
  if (!startup) return; // An older cached mount can still load this script.
  const reload = document.getElementById('bugman-startup-reload');
  reload.addEventListener('click', () => window.location.reload());
  let complete = false;
  const showProblem = (failed) => {
    if (complete) return;
    document.getElementById('bugman-startup-title').textContent = failed
        ? 'BugMan Graphs could not open' : 'Still opening BugMan Graphs';
    document.getElementById('bugman-startup-message').textContent =
        'Check your connection. Keep this tab open to continue waiting, or reload to try again.';
    reload.hidden = false;
  };
  const timer = setTimeout(() => showProblem(false), 30000);
  window.bugManStartup = {
    complete() {
      complete = true;
      clearTimeout(timer);
      startup.remove();
    },
    fail() { clearTimeout(timer); showProblem(true); },
  };
  // Resource failures do not always reject Flutter's callback-based loader.
  window.addEventListener('error', (event) => {
    if (event.target === window || event.target?.tagName === 'SCRIPT') {
      window.bugManStartup.fail();
    }
  }, true);
  window.addEventListener('unhandledrejection', () => window.bugManStartup.fail());
})();
