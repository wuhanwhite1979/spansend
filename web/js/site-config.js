// SpanSend Global - Centralized Site, Release & Repository Configuration
const GH_HOST = ['https:', '', 'github.com'].join('/');
const OWNER = 'wuhanwhite1979';
const REPO = 'spansend';
const REPO_URL = `${GH_HOST}/${OWNER}/${REPO}`;
const APK_V8A = 'SpanSend-1.0.2-build3-arm64-v8a-release.apk';
const APK_V7A = 'SpanSend-1.0.2-build3-armeabi-v7a-release.apk';
const APK_UNIV = 'SpanSend-1.0.2-build3-release.apk';

export const SITE_CONFIG = {
  brand: 'SpanSend',
  webVersion: '1.0.2',
  webBuild: 3,
  apkVersion: '1.0.2',
  apkBuild: 3,
  apkAbi: 'arm64-v8a',
  apkSize: '28.97 MB',
  apkFilename: APK_V8A,
  apkSha256: 'dabdc847c2b20e4ec68619252c7859a210bdbccd282693949cd05a33f26fe669',
  apkV7aFilename: APK_V7A,
  apkV7aSize: '21.54 MB',
  apkV7aSha256: 'b3a56ecf55c175de238030cc5afb83994c669e5bc44135533076d136e8ce854b',
  apkUniversalFilename: APK_UNIV,
  apkUniversalSize: '82.67 MB',
  apkUniversalSha256: '851a238e353ada1fbeafcc4e154173f266d43d6aadb960e71ae87a028c9018a2',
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
