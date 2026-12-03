import { layoutDeck, parseDeck, deckAdvice } from '../src/lib/slides'
import { buildPptx } from '../src/lib/slidesPptx'
;(globalThis as any).KokoSlides = {
  layout: (json: string) => JSON.stringify(layoutDeck(parseDeck(json))),
  advice: (json: string) => JSON.stringify(deckAdvice(parseDeck(json))),
  pptx: async (json: string) => {
    const buf: ArrayBuffer = await buildPptx(parseDeck(json) as any, 'arraybuffer' as any)
    let s = ''; const u = new Uint8Array(buf as any)
    for (let i = 0; i < u.length; i += 8192) s += String.fromCharCode(...u.subarray(i, i + 8192))
    return btoa(s)
  },
}
