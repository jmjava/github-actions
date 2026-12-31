const { test } = require("node:test");
const assert = require("node:assert/strict");
const { add } = require("./add");

test("add", () => {
  assert.equal(add(2, 3), 5);
});
