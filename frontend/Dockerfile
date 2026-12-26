# Production image for the Nuxt frontend: build stage and slim runtime. Set
# NUXT_PUBLIC_API_ORIGIN and NUXT_PUBLIC_API_BASE when the container starts.

FROM node:22-slim AS build

WORKDIR /app

COPY package.json package-lock.json ./
# postinstall (`nuxt prepare`) needs the sources, so it runs after the copy.
RUN npm ci --no-audit --no-fund --ignore-scripts

COPY . .
RUN npx nuxt prepare && npm run build

FROM node:22-slim AS runtime

WORKDIR /app

ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=3000

COPY --from=build /app/.output ./.output

USER node

EXPOSE 3000

CMD ["node", ".output/server/index.mjs"]
