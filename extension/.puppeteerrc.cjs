// Chrome for Testing is downloaded into this project (ignored by git), so the
// end-to-end run does not depend on anything in the user's home directory.
const { join } = require('node:path');

module.exports = {
  cacheDirectory: join(__dirname, '.cache', 'puppeteer'),
};
