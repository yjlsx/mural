import { describe, it, expect } from '@jest/globals';
import { translationCache } from '../src/cache';

describe('TranslationCache', () => {
  beforeEach(() => {
    translationCache.clear();
  });

  it('should cache and retrieve translations', () => {
    translationCache.set('Hello', '英语', '中文', '你好');
    const result = translationCache.get('Hello', '英语', '中文');
    expect(result).toBe('你好');
  });

  it('should return null for non-existent translations', () => {
    const result = translationCache.get('NonExistent', '英语', '中文');
    expect(result).toBeNull();
  });

  it('should be case-insensitive', () => {
    translationCache.set('hello', '英语', '中文', '你好');
    const result = translationCache.get('HELLO', '英语', '中文');
    expect(result).toBe('你好');
  });

  it('should handle whitespace', () => {
    translationCache.set('  hello  ', '英语', '中文', '你好');
    const result = translationCache.get('hello', '英语', '中文');
    expect(result).toBe('你好');
  });

  it('should track cache stats', () => {
    translationCache.set('Hello', '英语', '中文', '你好');
    translationCache.get('Hello', '英语', '中文');
    translationCache.get('Hello', '英语', '中文');
    
    const stats = translationCache.getStats();
    expect(stats.size).toBe(1);
    expect(stats.hitRate).toBeGreaterThan(0);
  });
});
