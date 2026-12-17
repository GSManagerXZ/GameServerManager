const path = require('node:path');
process.execPath = path.join(__dirname, 'bin', 'node');
process.argv[0] = process.execPath;
