import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'
import { fileURLToPath, URL } from 'node:url'

// 已绑定自定义域名：站点通过域名根路径访问，base 使用 '/'（历史 /hvv-major/ 子路径部署链接随之失效）
export default defineConfig({
  plugins: [vue()],
  base: '/',
  resolve: {
    alias: {
      '@': fileURLToPath(new URL('./src', import.meta.url)),
    },
  },
  build: {
    rollupOptions: {
      output: {
        manualChunks: {
          'vue-vendor': ['vue', 'vue-router', 'pinia'],
          'supabase-vendor': ['@supabase/supabase-js'],
          'element-plus': ['element-plus'],
        },
      },
    },
  },
  server: {
    port: 5173,
    open: true,
  },
})
