# ONE Fitness | Coaching App marketing site

Public site for [onefitnessworkout.com](https://onefitnessworkout.com), published to the Cloudflare Pages project `onefitness-site`.

```bash
npm install
npm run dev
npm run build
npm test
npm run lint
```

Production deploy (do not run unless publishing is approved):

```bash
npm run build
npx wrangler pages deploy dist --project-name=onefitness-site --branch=main
```
