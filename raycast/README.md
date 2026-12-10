# Night Conductor for Raycast

A companion to the [Night Conductor](https://github.com/jkkorn/Night-Conductor)
menu bar app: glance at your Claude usage without leaving Raycast.

## Commands

- **Claude Usage** (menu bar): weekly usage, plus a short-term window when the
  account reports one.

It reads the same source as the app: the official usage endpoint, using the
OAuth token Claude Code keeps in your Keychain.

## Run it

Requires Node.js 22.22.2 or newer.

```bash
cd raycast
npm ci --ignore-scripts
npm run dev      # opens in Raycast via `ray develop`
```

`npm run typecheck`, `npm run lint:source`, and `npm run build` check the extension locally.
