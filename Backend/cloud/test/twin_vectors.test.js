// Golden vectors shared with the Flutter app's Dart twin port.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { compareStrategies } from '../lib/twin.js';

const VECTORS = JSON.parse(readFileSync(new URL('./twin_vectors.json', import.meta.url), 'utf8'));

test('twin golden vectors: the JS engine still produces the shared expectations', () => {
  for (const [name, { input, expected }] of Object.entries(VECTORS)) {
    assert.deepEqual(JSON.parse(JSON.stringify(compareStrategies(input))), expected, name);
  }
});
