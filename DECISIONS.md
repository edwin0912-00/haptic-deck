# DECISIONS

| Date | Decision | Why |
|---|---|---|
| 2026-11-30 | The companion (EVE / WALL·E / DUO) also exists as a separate small web app: `web-companion/` (`node web-companion/server.mjs`, port 38920). | Owner: «дай веб, як окремий маленький еп вершн компаньона». |
| 2026-11-30 | One top dock for all modes: `web-companion/dock.js` (ENGINE · EVE · WALL·E · DUO + pressure, lid angle, sound output, stop). Other pages get it with one `<script>` tag; the engine deck gets it through the `/deck/` proxy, with no edit to `web-deck/`. | Owner: «придумай гарний док зверху для всіх». |
| 2026-11-30 | Default taken without a question: web sound goes to the device speakers (SPK); the real trackpad motor (PAD) starts only when the owner switches it on in the dock. | A page must not start the motor by itself; a remote phone would make the Mac buzz. Owner may change. |
