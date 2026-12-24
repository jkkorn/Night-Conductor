const raycast = require("@raycast/eslint-config");

module.exports = [
  { ignores: ["dist/**", ".raycast/**", "raycast-env.d.ts"] },
  ...raycast,
];
