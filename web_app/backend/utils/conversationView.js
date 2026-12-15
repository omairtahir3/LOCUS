/**
 * The shape a conversation takes when it leaves the server.
 *
 * Deliberately NOT the stored document. `transcript` is the verbatim words of
 * a private conversation and it is served only by
 * /event-logs/conversations/:id/transcript, asked for on purpose; every list
 * that mentions a conversation says that words exist and stops there. Three
 * routes now answer with conversations -- the day's timeline, the day's
 * conversation list, and one person's interaction history -- and they must all
 * tell the reader the same thing, so the shape lives here rather than three
 * times over.
 */

/**
 * Rewrite a conversation summary from the wearer's second person into third.
 *
 * Summaries are written to the wearer as "you" (conversationAgent.js tells the
 * model exactly that), which is right on the wearer's own phone. A caregiver
 * reads the same sentence about SOMEBODY ELSE in the web Today feed, where
 * "Someone asked you how you are coping with your medicines" reads as if the
 * app were addressing the caregiver. This turns it into "Someone asked them
 * how they are coping with their medicines" for that reader only.
 *
 * It uses "they/them/their", never the person's name: a summary is a sentence
 * or two, and "Faiza ... Faiza's ... Faiza" reads worse than the pronoun when
 * the page already names whose day is on screen. "you" as the object of a verb
 * or preposition becomes "them"; everywhere else (the subject of a verb) it
 * becomes "they". Done at read time so one stored summary serves both readers,
 * and so it is third person whichever provider wrote it and for summaries
 * already on disk.
 */
function toThirdPerson(text) {
  if (!text) return text;
  // Keep the replacement's capitalisation in step with the word it replaces,
  // so "Your" opening a sentence becomes "Their", not "their".
  const like = (sample, word) => /^[A-Z]/.test(sample)
    ? word.charAt(0).toUpperCase() + word.slice(1) : word;
  let s = String(text)
    .replace(/\byou're\b/gi,   m => like(m, 'they are'))
    .replace(/\byou've\b/gi,   m => like(m, 'they have'))
    .replace(/\byou'll\b/gi,   m => like(m, 'they will'))
    .replace(/\byou'd\b/gi,    m => like(m, 'they would'))
    .replace(/\byourself\b/gi, m => like(m, 'themselves'))
    .replace(/\byours\b/gi,    m => like(m, 'theirs'))
    .replace(/\byour\b/gi,     m => like(m, 'their'))
    .replace(/\byou are\b/gi,  m => like(m, 'they are'))
    .replace(/\byou were\b/gi, m => like(m, 'they were'))
    .replace(/\byou have\b/gi, m => like(m, 'they have'))
    .replace(/\byou had\b/gi,  m => like(m, 'they had'))
    .replace(/\byou will\b/gi, m => like(m, 'they will'))
    // "you" as the object of a verb or preposition: "asked you", "with you".
    .replace(/\b(asked|told|let|gave|give|giving|showed|show|shown|with|to|for|joined|saw|see|met|meet|thanked|reminded|offered|sent|helped|heard|near|beside|invited|called|brought|took|wished)\s+you\b/gi,
      (m, verb) => `${verb} them`)
    // Anything left is "you" as the subject of a verb.
    .replace(/\byou\b/gi, m => like(m, 'they'));
  return s;
}

/**
 * @param {object}   convo      the stored details.conversation
 * @param {function} [reframe]  rewrites the summary for the reader (see
 *   toThirdPerson). Passed by a caregiver-facing route; omitted for the
 *   wearer, whose second person is correct.
 */
function conversationFields(convo, reframe = null) {
  if (!convo) return {};
  const voice = typeof reframe === 'function' ? reframe : (s => s);
  return {
    conversation: {
      summary: convo.summary ? voice(convo.summary) : null,
      topics: convo.topics || null,
      status: convo.summary_status || null,
      heard_seconds: convo.heard_seconds || 0,
      has_transcript: Boolean(convo.transcript),
      transcript_expired: Boolean(convo.transcript_expired_at),
    },
  };
}

module.exports = { conversationFields, toThirdPerson };
