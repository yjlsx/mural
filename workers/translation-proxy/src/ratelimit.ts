/**
 * 简单的速率限制实现
 * 使用内存存储，适合单个 Worker 实例
 */

interface RateLimitConfig {
  maxRequests: number;
  windowMs: number;
}

interface RateLimitRecord {
  count: number;
  resetTime: number;
}

class RateLimiter {
  private store: Map<string, RateLimitRecord>;
  private config: RateLimitConfig;

  constructor(config: RateLimitConfig) {
    this.store = new Map();
    this.config = config;
  }

  check(key: string): { allowed: boolean; remaining: number; resetTime: number } {
    const now = Date.now();
    const record = this.store.get(key);

    // 清理过期记录
    if (record && record.resetTime < now) {
      this.store.delete(key);
    }

    const currentRecord = this.store.get(key);

    if (!currentRecord) {
      // 新请求
      this.store.set(key, {
        count: 1,
        resetTime: now + this.config.windowMs,
      });
      return {
        allowed: true,
        remaining: this.config.maxRequests - 1,
        resetTime: now + this.config.windowMs,
      };
    }

    if (currentRecord.count >= this.config.maxRequests) {
      // 超出限制
      return {
        allowed: false,
        remaining: 0,
        resetTime: currentRecord.resetTime,
      };
    }

    // 增加计数
    currentRecord.count++;
    return {
      allowed: true,
      remaining: this.config.maxRequests - currentRecord.count,
      resetTime: currentRecord.resetTime,
    };
  }

  // 定期清理过期记录
  cleanup() {
    const now = Date.now();
    for (const [key, record] of this.store.entries()) {
      if (record.resetTime < now) {
        this.store.delete(key);
      }
    }
  }
}

// 创建全局速率限制器
// 每个 IP 每分钟最多 60 个请求
export const globalRateLimiter = new RateLimiter({
  maxRequests: 60,
  windowMs: 60 * 1000, // 1 分钟
});

// 定期清理
setInterval(() => {
  globalRateLimiter.cleanup();
}, 60 * 1000);

export function getRateLimitHeaders(remaining: number, resetTime: number): Record<string, string> {
  return {
    'X-RateLimit-Limit': '60',
    'X-RateLimit-Remaining': remaining.toString(),
    'X-RateLimit-Reset': Math.floor(resetTime / 1000).toString(),
  };
}
