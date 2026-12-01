// Every icon in assets/app-icons/ becomes an alternate app icon for Settings → App icon (named in PascalCase,
// "ocean-black.png" → "OceanBlack").
/* global __dirname */
const fs = require('fs');
const path = require('path');

const pascal = (s) => s.replace(/(^|-)(\w)/g, (_, __, c) => c.toUpperCase());
const alternates = fs.readdirSync(path.join(__dirname, 'assets/app-icons'))
  .filter((f) => f.endsWith('.png'))
  .sort()
  .map((f) => ({ name: pascal(f.replace('.png', '')), ios: `./assets/app-icons/${f}` }));

// A new id for every build (the UTC time it was made), sent with each request so the server can tell which build is on
// the phone (src/lib/build.ts). expo-constants reads this config into a Release build while Xcode builds it, so every
// build gets its own.
const buildId = process.env.TALLY_BUILD_ID || new Date().toISOString().replace(/[-:]/g, '').replace(/\.\d+Z$/, 'Z');

module.exports = ({ config }) => ({
  ...config,
  extra: { ...config.extra, buildId },
  plugins: [...config.plugins, ['expo-alternate-app-icons', alternates]],
});
