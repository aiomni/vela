import { render } from "@xsolid/dom";
import { BehaviorSubject, combineLatest, map, startWith, Subject, switchMap, timer } from "rxjs";
import copy from "./copy.json";
import fallback from "./release-fallback.json";
import { repository, releasesApi, releasesUrl, selectDownload } from "./releases.mjs";
import { installGlassRefraction } from "./glass.mjs";
import { icon } from "./icons.jsx";
import comic from "../assets/vela-comic.avif";
import orbit from "../assets/vela-orbit.avif";
import "./site.css";

function readPreference(key) {
  try {
    return localStorage.getItem(key);
  } catch {
    return null;
  }
}

function savePreference(key, value) {
  try {
    localStorage.setItem(key, value);
  } catch {
    // The controls also work when browser storage is unavailable.
  }
}

const locale = new BehaviorSubject(readPreference("vela.site.language") === "zh-CN" ? "zh-CN" : "en");
const feature = new BehaviorSubject(0);
const displaysDisconnected = new BehaviorSubject(true);
const download = new BehaviorSubject(fallback);

const messages = locale.pipe(map((language) => copy[language]));
const t = (key) => messages.pipe(map((message) => message[key]));
const displayCopy = messages.pipe(map((message) => message.displayPreview));
const displayText = (key) => displayCopy.pipe(map((message) => message[key]));
const featureOptions = [
  { glyph: "displayOff", activeRow: 1 },
  { glyph: "awake", activeRow: 0 },
  { glyph: "agent", activeRow: 0 },
  { glyph: "remote", activeRow: 0 },
];
const demo = combineLatest([messages, feature]).pipe(
  map(([message, index]) => message.demos[index])
);
const downloadUrl = download.pipe(map((release) => release.downloadUrl));
const checksum = download.pipe(map((release) => release.checksumUrl));
const greet = new Subject();
const greeting = greet.pipe(
  switchMap(() => timer(1000).pipe(map(() => false), startWith(true))),
  startWith(false)
);

locale.subscribe((language) => {
  document.documentElement.lang = language;
  document.title = copy[language].title;
});

function toggleLanguage() {
  const language = locale.value === "en" ? "zh-CN" : "en";
  locale.next(language);
  savePreference("vela.site.language", language);
}

function Brand() {
  return <a class="brand" href="#top">
    <img src="./vela-mark.svg" width="28" height="28" alt="" />
    <span>Vela</span>
  </a>;
}

function DownloadButton() {
  return <a class="primary-button" href={downloadUrl}>
    {icon("download")}{t("downloadMac")}
  </a>;
}

function DisplayChoice(disconnected, label) {
  return <button
    type="button"
    aria-pressed={displaysDisconnected.pipe(map((value) => String(value === disconnected)))}
    onClick={() => displaysDisconnected.next(disconnected)}
  >
    {displayText(label)}
  </button>;
}

function DisplayMonitor(virtual) {
  const active = displaysDisconnected.pipe(map((disconnected) => virtual === disconnected));
  const status = combineLatest([displayCopy, active]).pipe(map(([message, isActive]) =>
    isActive ? message.online : virtual ? message.standby : message.disconnected
  ));
  return <div class="display-monitor" data-active={active.pipe(map(String))}>
    <div class="monitor-label">
      <span>{icon("remote")}{displayText(virtual ? "virtual" : "physical")}</span>
      <span class="monitor-status">{status}</span>
    </div>
    <div class="monitor-screen" aria-hidden="true">
      <div class="monitor-wallpaper"></div>
      <div class="monitor-idle">{icon("awake")}</div>
      <div class="monitor-window">
        <div class="monitor-window-title">
          <span class="window-controls"><i></i><i></i><i></i></span>
          <span>{displayText("task")}</span>
        </div>
        <div class="monitor-rows">
          {["opened", "checked", "report"].map((step, index) =>
            <div class={index === 2 ? "monitor-row is-running" : "monitor-row"}>
              {index === 2 ? <i></i> : icon("check")}
              <span>{displayText(step)}</span>
            </div>
          )}
        </div>
      </div>
    </div>
  </div>;
}

function DisplayDemo() {
  const outcome = combineLatest([displayCopy, displaysDisconnected]).pipe(
    map(([message, disconnected]) => disconnected ? message.virtualStatus : message.physicalStatus)
  );
  return <section class="display-demo glass-surface" id="display-demo" aria-labelledby="display-demo-title">
    <div class="display-demo-header">
      <h2 id="display-demo-title">{displayText("title")}</h2>
      <div class="display-controls" role="group" aria-label={displayText("controlLabel")}>
        {DisplayChoice(false, "screensOn")}
        {DisplayChoice(true, "screensOff")}
      </div>
    </div>
    <div class="display-monitors">
      {DisplayMonitor(false)}
      {DisplayMonitor(true)}
    </div>
    <div class="display-feedback" role="status">
      <span class="awake-indicator" aria-hidden="true"></span>
      <strong>{displayText("awake")}</strong>
      <span>{outcome}</span>
    </div>
  </section>;
}

function Storyboard() {
  return <figure class="storyboard">
    <div class="comic-art">
      <img src={comic} width="1280" height="960" alt={t("storyAlt")} loading="lazy" />
      <ol class="comic-captions" role="list">
        {[0, 1, 2, 3].map((index) => <li>{messages.pipe(map(({ storySteps }) => storySteps[index]))}</li>)}
      </ol>
    </div>
    <figcaption>{t("storyCaption")}</figcaption>
  </figure>;
}

function FeatureRow(index, glyph) {
  const item = messages.pipe(map((message) => message.demos[index]));
  return <button type="button" class="feature-row" aria-pressed={feature.pipe(map((active) => String(active === index)))} aria-controls="feature-preview" onClick={() => feature.next(index)}>
    <span class="feature-icon">{icon(glyph)}</span>
    <span>
      <span class="feature-title">{item.pipe(map(({ title }) => title))}</span>
      <span class="feature-summary">{item.pipe(map(({ summary }) => summary))}</span>
    </span>
  </button>;
}

function Preview() {
  return <figure class="feature-preview" id="feature-preview">
    <div class="preview-window glass-surface">
      <div class="preview-bar">
        <span class="window-controls" aria-hidden="true"><i></i><i></i><i></i></span>
        <span>{demo.pipe(map(({ heading }) => heading))}</span>
        <span class="preview-name">Vela</span>
      </div>
      <div class="preview-body">
        {[0, 1, 2].map((index) =>
          <div class="preview-row">
            <span>{demo.pipe(map(({ rows }) => rows[index][0]))}</span>
            <span class="preview-status" data-active={feature.pipe(map((active) => String(featureOptions[active].activeRow === index)))}>
              {demo.pipe(map(({ rows }) => rows[index][1]))}
            </span>
          </div>
        )}
        <p>{demo.pipe(map(({ note }) => note))}</p>
      </div>
    </div>
    {Companion()}
    <figcaption>{t("previewNote")}</figcaption>
  </figure>;
}

function Companion() {
  return <div class="companion-art">
    <img src={orbit} width="1280" height="960" alt="" loading="lazy" />
    <div class="companion-echo" aria-hidden="true"></div>
    <button type="button" class="companion" aria-label={t("petAction")} data-greeting={greeting.pipe(map(String))} onClick={greet}>
      <span class="companion-body" aria-hidden="true">
        <span class="companion-face">
          <span class="companion-eye"></span>
          <span class="companion-eye"></span>
        </span>
      </span>
      <span class="companion-caption" aria-hidden="true">{t("petCaption")}</span>
    </button>
    <span class="sr-only" role="status">
      {combineLatest([messages, greeting]).pipe(map(([message, active]) => active ? message.petReply : ""))}
    </span>
  </div>;
}

function App() {
  return <>
    <a class="skip-link" href="#main">{t("skip")}</a>
    <header class="site-header glass-surface">
      <div class="header-inner">
        {Brand()}
        <nav aria-label={t("nav")}>
          <a class="story-nav-link" href="#how-it-works">{t("howItWorks")}</a>
          <a href="#features">{t("features")}</a>
          <a href="#download">{t("download")}</a>
        </nav>
        <div class="header-tools">
          <a class="icon-button github-link" href={repository} aria-label="GitHub" title="GitHub">{icon("github")}</a>
          <button type="button" class="language-button" aria-label={t("language")} title={t("language")} onClick={toggleLanguage}>
            {locale.pipe(map((language) => language === "en" ? "中文" : "EN"))}
          </button>
        </div>
      </div>
    </header>
    <main id="main">
      <section class="hero" aria-labelledby="hero-title">
        <div class="container hero-copy">
          <p class="eyebrow">{t("heroLabel")}</p>
          <h1 id="hero-title"><span>{t("heroFirst")}</span>{" "}<em>{t("heroSecond")}</em></h1>
          <p class="hero-description">{t("heroText")}</p>
          <div class="hero-action">
            {DownloadButton()}
            <a class="secondary-button glass-surface" href="#display-demo">{t("previewCta")}</a>
          </div>
          <small class="hero-requirements">{t("requirements")}</small>
        </div>
        {DisplayDemo()}
      </section>
      <section class="story-section container" id="how-it-works" aria-labelledby="story-title">
        <div class="story-copy">
          <p class="eyebrow">{t("howItWorks")}</p>
          <h2 id="story-title">{t("storyHeading")}</h2>
          <p>{t("storyText")}</p>
        </div>
        {Storyboard()}
      </section>
      <section class="features" id="features" aria-labelledby="features-title">
        <div class="container">
          <h2 id="features-title" class="feature-heading">
            <span>{t("featureHeading")}</span>{" "}<span>{t("featureHeadingTail")}</span>
          </h2>
          <div class="feature-layout">
            <div class="feature-list" role="group" aria-label={t("demoLabel")}>
              {featureOptions.map(({ glyph }, index) => FeatureRow(index, glyph))}
            </div>
            {Preview()}
          </div>
        </div>
      </section>
      <section class="download-panel" id="download" aria-labelledby="download-title">
        <div class="container download-inner">
          <div class="download-copy">
            <p class="eyebrow">{t("download")}</p>
            <h2 id="download-title">{t("downloadHeading")}</h2>
            <p>{t("install")}</p>
          </div>
          <div class="release">
            {DownloadButton()}
            <p class="release-meta">
              {combineLatest([download, messages]).pipe(map(([release, message]) =>
                `v${release.version} · ${message.signedDmg} · ${(release.size / 1e6).toFixed(1)} MB`
              ))}
            </p>
            <small>{t("requirements")}</small>
            <div class="release-links">
              <a href={download.pipe(map((release) => release.notesUrl))}>{t("releaseNotes")}</a>
              <a href={checksum} hidden={download.pipe(map((release) => !release.checksumUrl))}>{t("checksums")}</a>
            </div>
          </div>
        </div>
      </section>
    </main>
    <footer class="site-footer">
      <div class="container footer-inner">
        {Brand()}
        <div class="footer-links">
          <a href={locale.pipe(map((language) => `${repository}/blob/main/README${language === "en" ? "" : ".zh-CN"}.md`))}>{t("docs")}</a>
          <a href={`${releasesUrl}/latest`}>{t("latestRelease")}</a>
          <a href={releasesUrl}>{t("otherReleases")}</a>
          <a href={repository}>{t("source")}</a>
        </div>
      </div>
    </footer>
  </>;
}

render(() => <App />, document.getElementById("app"));
installGlassRefraction(document.querySelectorAll(".glass-surface"));

try {
  const response = await fetch(releasesApi, { signal: AbortSignal.timeout(5000) });
  if (response.ok) {
    const release = selectDownload(await response.json(), fallback);
    if (release) download.next(release);
  }
} catch {
  // The verified release bundled with the site remains available.
}
