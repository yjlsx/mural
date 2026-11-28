/**
 * 翻译缓存实现
 * 缓存常见翻译以减少 API 调用
 */

interface CacheEntry {
  translation: string;
  timestamp: number;
  hits: number;
}

class TranslationCache {
  private cache: Map<string, CacheEntry>;
  private maxSize: number;
  private ttl: number; // Time to live in milliseconds

  constructor(maxSize: number = 1000, ttl: number = 24 * 60 * 60 * 1000) {
    this.cache = new Map();
    this.maxSize = maxSize;
    this.ttl = ttl;
  }

  getCacheKey(text: string, sourceLang: string, targetLang: string): string {
    // 简单的缓存键生成
    return `${sourceLang}:${targetLang}:${text.toLowerCase().trim()}`;
  }

  get(text: string, sourceLang: string, targetLang: string): string | null {
    const key = this.getCacheKey(text, sourceLang, targetLang);
    const entry = this.cache.get(key);

    if (!entry) {
      return null;
    }

    // 检查是否过期
    if (Date.now() - entry.timestamp > this.ttl) {
      this.cache.delete(key);
      return null;
    }

    // 增加命中次数
    entry.hits++;
    return entry.translation;
  }

  set(text: string, sourceLang: string, targetLang: string, translation: string): void {
    const key = this.getCacheKey(text, sourceLang, targetLang);

    // 如果缓存已满，删除最少使用的条目
    if (this.cache.size >= this.maxSize) {
      this.evictLeastUsed();
    }

    this.cache.set(key, {
      translation,
      timestamp: Date.now(),
      hits: 0,
    });
  }

  private evictLeastUsed(): void {
    let leastUsedKey: string | null = null;
    let leastHits = Infinity;

    for (const [key, entry] of this.cache.entries()) {
      if (entry.hits < leastHits) {
        leastHits = entry.hits;
        leastUsedKey = key;
      }
    }

    if (leastUsedKey) {
      this.cache.delete(leastUsedKey);
    }
  }

  getStats(): { size: number; maxSize: number; hitRate: number } {
    let totalHits = 0;
    for (const entry of this.cache.values()) {
      totalHits += entry.hits;
    }

    return {
      size: this.cache.size,
      maxSize: this.maxSize,
      hitRate: this.cache.size > 0 ? totalHits / this.cache.size : 0,
    };
  }

  clear(): void {
    this.cache.clear();
  }
}

// 创建全局缓存实例
export const translationCache = new TranslationCache(1000, 24 * 60 * 60 * 1000);
