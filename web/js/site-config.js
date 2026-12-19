// SpanSend Global - Centralized Site, Release & Repository Configuration
const GH_HOST = ['https:', '', 'github.com'].join('/');
const OWNER = 'wuhanwhite1979';
const REPO = 'spansend';
const REPO_URL = `${GH_HOST}/${OWNER}/${REPO}`;
const APK_V8A = 'SpanSend-1.0.1-build2-arm64-v8a-release.apk';
const APK_V7A = 'SpanSend-1.0.1-build2-armeabi-v7a-release.apk';
const APK_UNIV = 'SpanSend-1.0.1-build2-release.apk';

export const SITE_CONFIG = {
  brand: 'SpanSend',
  webVersion: '1.0.1',
  webBuild: 2,
  apkVersion: '1.0.1',
  apkBuild: 2,
  apkAbi: 'arm64-v8a',
  apkSize: '28.97 MB',
  apkFilename: APK_V8A,
  apkSha256: '6d0944a47444a7c418d1e6587aee25b78e9b4c66c1989383e2135f3d07c8050b',
  apkV7aFilename: APK_V7A,
  apkV7aSize: '21.50 MB',
  apkV7aSha256: '6317d024a0f1b350072cda6c86c4b39e6eff3097f78463ac4c007249d4f9f8b1',
  apkUniversalFilename: APK_UNIV,
  apkUniversalSize: '82.62 MB',
  apkUniversalSha256: '147d9586558c274fca1a144c1bc08838d9400d471c5b25fb81add867f2b2427c',
  certSha256: '481668ef8aa6ae1612bb277f3d3f6b6ad9cdfbaf4ae5a471b83ec6c8fa2e4cbe',
  githubOwner: OWNER,
  githubRepo: REPO,
  githubUrl: REPO_URL,
  releasesUrl: `${REPO_URL}/releases/latest`,
  apkDownloadUrl: `${REPO_URL}/releases/latest/download/${APK_V8A}`,
  apkV7aDownloadUrl: `${REPO_URL}/releases/latest/download/${APK_V7A}`,
  apkUniversalDownloadUrl: `${REPO_URL}/releases/latest/download/${APK_UNIV}`,
  issuesUrl: `${REPO_URL}/issues`,
  salesEmail: 'wuhanwhite1979@gmail.com',
  webUrl: 'https://spansend.minicastai.com',
  appUrl: './app.html',
  relayWss: 'wss://relay.minicastai.com/mqtt',
  relayMqtts: 'relay.minicastai.com:8883',
};
