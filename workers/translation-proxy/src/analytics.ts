/**
 * 简单的分析统计
 */

interface AnalyticsData {
  totalRequests: number;
  successfulRequests: number;
  failedRequests: number;
  totalTokens: number;
  languagePairs: Map<string, number>;
  startTime: number;
}

class Analytics {
  private data: AnalyticsData;

  constructor() {
    this.data = {
      totalRequests: 0,
      successfulRequests: 0,
      failedRequests: 0,
      totalTokens: 0,
      languagePairs: new Map(),
      startTime: Date.now(),
    };
  }

  recordRequest(success: boolean, sourceLang?: string, targetLang?: string, tokens?: number) {
    this.data.totalRequests++;
    
    if (success) {
      this.data.successfulRequests++;
    } else {
      this.data.failedRequests++;
    }

    if (tokens) {
      this.data.totalTokens += tokens;
    }

    if (sourceLang && targetLang) {
      const pair = `${sourceLang}->${targetLang}`;
      this.data.languagePairs.set(pair, (this.data.languagePairs.get(pair) || 0) + 1);
    }
  }

  getStats() {
    const uptime = Date.now() - this.data.startTime;
    const uptimeMinutes = Math.floor(uptime / 60000);

    return {
      totalRequests: this.data.totalRequests,
      successfulRequests: this.data.successfulRequests,
      failedRequests: this.data.failedRequests,
      successRate: this.data.totalRequests > 0 
        ? (this.data.successfulRequests / this.data.totalRequests * 100).toFixed(2) + '%'
        : '0%',
      totalTokens: this.data.totalTokens,
      estimatedCost: '$' + (this.data.totalTokens / 1000000 * 0.6).toFixed(4),
      uptime: uptimeMinutes < 60 
        ? `${uptimeMinutes} minutes`
        : `${Math.floor(uptimeMinutes / 60)} hours`,
      topLanguagePairs: Array.from(this.data.languagePairs.entries())
        .sort((a, b) => b[1] - a[1])
        .slice(0, 5)
        .map(([pair, count]) => ({ pair, count })),
    };
  }

  reset() {
    this.data = {
      totalRequests: 0,
      successfulRequests: 0,
      failedRequests: 0,
      totalTokens: 0,
      languagePairs: new Map(),
      startTime: Date.now(),
    };
  }
}

export const analytics = new Analytics();
