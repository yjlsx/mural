/**
 * Mural Translation Proxy
 * 
 * 为 Mural iOS 应用提供免费的翻译代理服务
 * 用户无需配置 API key，直接使用
 */

import { globalRateLimiter, getRateLimitHeaders } from './ratelimit';
import { translationCache } from './cache';
import { analytics } from './analytics';

interface Env {
  OPENAI_API_KEY?: string;
  DEEPL_API_KEY?: string;
}

interface TranslationRequest {
  text: string;
  source_language: string;
  target_language: string;
  stream?: boolean;
}

interface ChatMessage {
  role: string;
  content: string;
}

// 支持的语言映射
const LANGUAGE_MAP: Record<string, { openai: string; deepl: string }> = {
  '中文': { openai: 'Chinese', deepl: 'ZH' },
  '英语': { openai: 'English', deepl: 'EN' },
  '日语': { openai: 'Japanese', deepl: 'JA' },
  '韩语': { openai: 'Korean', deepl: 'KO' },
  '法语': { openai: 'French', deepl: 'FR' },
  '德语': { openai: 'German', deepl: 'DE' },
  '西班牙语': { openai: 'Spanish', deepl: 'ES' },
  '俄语': { openai: 'Russian', deepl: 'RU' },
};

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    // CORS headers
    const corsHeaders = {
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
      'Access-Control-Allow-Headers': 'Content-Type, Authorization',
    };

    if (request.method === 'OPTIONS') {
      return new Response(null, { headers: corsHeaders });
    }

    const url = new URL(request.url);

    // 健康检查
    if (url.pathname === '/health') {
      return Response.json({ status: 'ok', timestamp: Date.now() }, { headers: corsHeaders });
    }

    // 分析统计端点
    if (url.pathname === '/stats') {
      const stats = analytics.getStats();
      const cacheStats = translationCache.getStats();
      return Response.json({ 
        analytics: stats,
        cache: cacheStats 
      }, { headers: corsHeaders });
    }

    // 速率限制检查
    const clientIP = request.headers.get('CF-Connecting-IP') || 'unknown';
    const rateLimitResult = globalRateLimiter.check(clientIP);
    
    if (!rateLimitResult.allowed) {
      return Response.json(
        { error: 'Too many requests', retryAfter: Math.ceil((rateLimitResult.resetTime - Date.now()) / 1000) },
        { 
          status: 429,
          headers: {
            ...corsHeaders,
            ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
            'Retry-After': Math.ceil((rateLimitResult.resetTime - Date.now()) / 1000).toString(),
          }
        }
      );
    }

    // OpenAI 兼容的翻译端点
    if (url.pathname === '/v1/chat/completions') {
      return handleChatCompletions(request, env, corsHeaders, rateLimitResult);
    }

    // 简化的翻译端点
    if (url.pathname === '/translate') {
      return handleTranslate(request, env, corsHeaders, rateLimitResult);
    }

    return new Response('Not Found', { status: 404, headers: corsHeaders });
  },
};

async function handleChatCompletions(
  request: Request,
  env: Env,
  corsHeaders: Record<string, string>,
  rateLimitResult: { allowed: boolean; remaining: number; resetTime: number }
): Promise<Response> {
  let success = false;
  let tokens = 0;

  try {
    const body = await request.json() as any;
    const { messages, stream = false } = body;

    if (!messages || !Array.isArray(messages)) {
      analytics.recordRequest(false);
      return Response.json({ error: 'Invalid request: messages required' }, { 
        status: 400, 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
        }
      });
    }

    // 使用 OpenAI API
    if (!env.OPENAI_API_KEY) {
      analytics.recordRequest(false);
      return Response.json({ error: 'Service temporarily unavailable' }, { 
        status: 503, 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
        }
      });
    }

    const openaiRequest = {
      model: 'gpt-4o-mini',
      messages,
      temperature: 0.2,
      stream,
    };

    const openaiResponse = await fetch('https://api.openai.com/v1/chat/completions', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${env.OPENAI_API_KEY}`,
      },
      body: JSON.stringify(openaiRequest),
    });

    if (!openaiResponse.ok) {
      const error = await openaiResponse.text();
      console.error('OpenAI API error:', error);
      analytics.recordRequest(false);
      return Response.json({ error: 'Translation service error' }, { 
        status: openaiResponse.status, 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
        }
      });
    }

    if (stream) {
      success = true;
      analytics.recordRequest(true);
      // 流式响应
      return new Response(openaiResponse.body, {
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
          'Content-Type': 'text/event-stream',
          'Cache-Control': 'no-cache',
          'Connection': 'keep-alive',
        },
      });
    } else {
      // 非流式响应
      const data = await openaiResponse.json() as any;
      tokens = data.usage?.total_tokens || 0;
      success = true;
      analytics.recordRequest(true, undefined, undefined, tokens);
      return Response.json(data, { 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
        }
      });
    }
  } catch (error) {
    console.error('Error in handleChatCompletions:', error);
    analytics.recordRequest(false);
    return Response.json({ error: 'Internal server error' }, { 
      status: 500, 
      headers: {
        ...corsHeaders,
        ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
      }
    });
  }
}

async function handleTranslate(
  request: Request,
  env: Env,
  corsHeaders: Record<string, string>,
  rateLimitResult: { allowed: boolean; remaining: number; resetTime: number }
): Promise<Response> {
  let success = false;
  let sourceLang = '';
  let targetLang = '';
  let tokens = 0;

  try {
    const body = await request.json() as TranslationRequest;
    const { text, source_language, target_language, stream = false } = body;

    if (!text || !target_language) {
      analytics.recordRequest(false);
      return Response.json({ error: 'text and target_language required' }, { 
        status: 400, 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
        }
      });
    }

    sourceLang = source_language;
    targetLang = target_language;

    // 检查缓存（仅非流式请求）
    if (!stream) {
      const cached = translationCache.get(text, source_language, target_language);
      if (cached) {
        success = true;
        analytics.recordRequest(true, source_language, target_language, 0);
        return Response.json({
          translation: cached,
          source_language,
          target_language,
          cached: true,
        }, { 
          headers: {
            ...corsHeaders,
            ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
            'X-Cache': 'HIT',
          }
        });
      }
    }

    // 构建 OpenAI 格式的请求
    const sourceLangName = LANGUAGE_MAP[source_language]?.openai || source_language;
    const targetLangName = LANGUAGE_MAP[target_language]?.openai || target_language;

    const systemPrompt = source_language === '自动识别'
      ? `You are a professional translator. Translate the following text to ${targetLangName}. Only output the translation, no explanations.`
      : `You are a professional translator. Translate the following text from ${sourceLangName} to ${targetLangName}. Only output the translation, no explanations.`;

    const messages: ChatMessage[] = [
      { role: 'system', content: systemPrompt },
      { role: 'user', content: text },
    ];

    const openaiRequest = {
      model: 'gpt-4o-mini',
      messages,
      temperature: 0.2,
      stream,
    };

    if (!env.OPENAI_API_KEY) {
      analytics.recordRequest(false, sourceLang, targetLang);
      return Response.json({ error: 'Service temporarily unavailable' }, { 
        status: 503, 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
        }
      });
    }

    const openaiResponse = await fetch('https://api.openai.com/v1/chat/completions', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${env.OPENAI_API_KEY}`,
      },
      body: JSON.stringify(openaiRequest),
    });

    if (!openaiResponse.ok) {
      analytics.recordRequest(false, sourceLang, targetLang);
      return Response.json({ error: 'Translation failed' }, { 
        status: openaiResponse.status, 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
        }
      });
    }

    if (stream) {
      success = true;
      analytics.recordRequest(true, sourceLang, targetLang);
      return new Response(openaiResponse.body, {
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
          'Content-Type': 'text/event-stream',
          'Cache-Control': 'no-cache',
          'X-Cache': 'MISS',
        },
      });
    } else {
      const data = await openaiResponse.json() as any;
      const translation = data.choices[0].message.content;
      tokens = data.usage?.total_tokens || 0;
      
      // 存入缓存
      translationCache.set(text, sourceLang, targetLang, translation);
      
      success = true;
      analytics.recordRequest(true, sourceLang, targetLang, tokens);
      
      return Response.json({
        translation,
        source_language: sourceLang,
        target_language: targetLang,
        cached: false,
      }, { 
        headers: {
          ...corsHeaders,
          ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
          'X-Cache': 'MISS',
        }
      });
    }
  } catch (error) {
    console.error('Error in handleTranslate:', error);
    analytics.recordRequest(false, sourceLang, targetLang);
    return Response.json({ error: 'Internal server error' }, { 
      status: 500, 
      headers: {
        ...corsHeaders,
        ...getRateLimitHeaders(rateLimitResult.remaining, rateLimitResult.resetTime),
      }
    });
  }
}
