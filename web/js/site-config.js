// SpanSend Global - Centralized Site, Release & Repository Configuration
const GH_HOST = ['https:', '', 'github.com'].join('/');
const OWNER = 'wuhanwhite1979';
const REPO = 'spansend';
const REPO_URL = `${GH_HOST}/${OWNER}/${REPO}`;
const APK_FILE = 'SpanSend-1.0.0-arm64-v8a-release.apk';

export const SITE_CONFIG = {
  brand: 'SpanSend',
  webVersion: '1.0.1',
  webBuild: 2,
  apkVersion: '1.0.0',
  apkBuild: 1,
  apkAbi: 'arm64-v8a',
  apkSize: '28.97 MB',
  apkFilename: APK_FILE,
  apkSha256: '7689f5e609f73a4758979770c78ab793e07a9367a1ba87a08c01c0bdd2b78646',
  certSha256: '481668ef8aa6ae1612bb277f3d3f6b6ad9cdfbaf4ae5a471b83ec6c8fa2e4cbe',
  githubOwner: OWNER,
  githubRepo: REPO,
  githubUrl: REPO_URL,
  releasesUrl: `${REPO_URL}/releases/latest`,
  apkDownloadUrl: `${REPO_URL}/releases/latest/download/${APK_FILE}`,
  issuesUrl: `${REPO_URL}/issues`,
  salesEmail: 'wuhanwhite1979@gmail.com',
  webUrl: 'https://spansend.minicastai.com',
  appUrl: './app.html',
  relayWss: 'wss://relay.minicastai.com/mqtt',
  relayMqtts: 'relay.minicastai.com:8883',
};
