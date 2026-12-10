import java.io.IOException;
import java.util.*;
import java.util.function.Predicate;
import org.languagetool.AnalyzedTokenReadings;
import org.languagetool.JLanguageTool;

final class PortugueseContext {
    record Edit(int start, int end, List<String> replacements) {}
    record ProtectedWord(int start, int end, String word) {}
    record Review(List<Edit> edits, List<ProtectedWord> protectedWords, List<PortugueseSyntax.SubjectNoun> subjectNouns) {
        boolean preservesWords(int start, int end, String replacement) {
            var words = Arrays.asList(replacement.split("[^\\p{L}\\p{M}]+"));
            return protectedWords.stream().noneMatch(word -> start < word.end() && end > word.start()
                && !words.contains(word.word()));
        }

        List<String> rankSubjectSpelling(JLanguageTool checker, int start, int end, List<String> replacements)
                throws IOException {
            for (var noun : subjectNouns) {
                if (noun.start() == start && noun.end() == end) return noun.compatible(checker, replacements);
            }
            return replacements;
        }
    }

    private static final Set<String> SINGULAR_SUBJECTS = Set.of(
        "você", "voce", "ele", "ela", "isso", "isto", "aquilo", "tudo", "nada"
    );
    private static final Set<String> DETERMINERS = Set.of(
        "o", "a", "os", "as", "um", "uma", "uns", "umas",
        "meu", "minha", "meus", "minhas", "seu", "sua", "seus", "suas"
    );
    private static final Set<String> FEMININE = Set.of("a", "as", "uma", "umas", "minha", "minhas", "sua", "suas");
    private static final Set<String> INTENSIFIERS = Set.of("muito", "pouco", "bastante", "realmente", "mais", "menos", "tão");
    private static final Set<String> NOUN_PREPOSITIONS = Set.of(
        "de", "do", "da", "dos", "das", "sobre", "com", "sem"
    );
    private static final Set<String> COORDINATORS = Set.of("e", "ou");
    private static final Set<String> OBJECT_PRONOUNS = Set.of("o", "a", "os", "as", "me", "te", "se", "nos", "vos", "lhe", "lhes");
    private static final Set<String> NEGATION = Set.of("não", "nao");
    private static final Set<String> TEMPORAL_ADVERBS = Set.of("ainda", "já", "ja", "também", "tambem", "só", "so");
    private static final Set<String> LOCATIVE = Set.of("aqui", "ali", "lá", "aí", "em", "no", "na", "nos", "nas");
    private static final Set<String> DEMONSTRATIVES = Set.of("isso", "isto", "aquilo");
    private static final Set<String> CLAUSE_LINKS = Set.of("que", "se");
    private static final Set<String> PREDICATES = Set.of(
        "bem", "mal", "certo", "errado", "correto", "pronto", "pronta", "feito", "feita",
        "possível", "necessário", "necessária", "suficiente", "difícil", "fácil", "verdade", "mentira", "bom", "boa"
    );
    private static final Map<String, String> FIRST_PERSON_PLURAL = Map.of(
        "vai", "vamos", "foi", "fomos", "tem", "temos", "está", "estamos", "pode", "podemos",
        "quer", "queremos", "sabe", "sabemos", "precisa", "precisamos", "faz", "fazemos"
    );
    // One-codepoint replacements keep the user's case and the token's UTF-16 length.
    private static final Map<Character, String> VOWELS = Map.of(
        'a', "áàâã", 'e', "éê", 'i', "í", 'o', "óôõ", 'u', "ú", 'c', "ç"
    );

    static Review review(JLanguageTool checker, String text) throws IOException {
        List<Edit> result = new ArrayList<>();
        List<ProtectedWord> protectedWords = new ArrayList<>();
        List<PortugueseSyntax.SubjectNoun> subjectNouns = new ArrayList<>();
        int offset = 0;
        for (String sentence : checker.sentenceTokenize(text)) {
            int start = text.indexOf(sentence, offset);
            if (start < 0) break;
            var tokens = Arrays.stream(checker.getAnalyzedSentence(sentence).getTokensWithoutWhitespace())
                .filter(token -> !token.getToken().isBlank()).toList();
            PortugueseSyntax.review(checker, tokens, start, result, protectedWords, subjectNouns);
            reviewSentence(checker, tokens, start, result, protectedWords);
            offset = start + sentence.length();
        }
        return new Review(result, protectedWords, subjectNouns);
    }

    private static void reviewSentence(JLanguageTool checker, List<AnalyzedTokenReadings> words,
                                       int offset, List<Edit> result, List<ProtectedWord> protectedWords) throws IOException {
        for (int index = 0; index < words.size(); index++) {
            var current = words.get(index);
            String word = lower(current);
            var previous = index > 0 ? words.get(index - 1) : null;
            var next = index + 1 < words.size() ? words.get(index + 1) : null;
            var after = index + 2 < words.size() ? words.get(index + 2) : null;

            if (isFiniteVerb(current) && index >= 2) {
                var antecedent = words.get(index - 2);
                if ((COORDINATORS.contains(lower(previous)) && isFiniteVerb(antecedent))
                        || (OBJECT_PRONOUNS.contains(lower(previous)) && hasTag(antecedent, tag ->
                            tag.startsWith("PP") && tag.length() > 5 && tag.charAt(5) == 'N'))) {
                    protectedWords.add(new ProtectedWord(offset + current.getStartPos(), offset + current.getEndPos(), current.getToken()));
                    continue;
                }
            }

            if (index == 0 && word.equals("nos") && FIRST_PERSON_PLURAL.containsKey(lower(next))
                    && isInfinitive(after)
                    && (index + 3 >= words.size() || !DETERMINERS.contains(lower(words.get(index + 3))))) {
                add(result, current, "nós", offset);
                add(result, next, FIRST_PERSON_PLURAL.get(lower(next)), offset);
                continue;
            }

            int subjectIndex = index - 1;
            boolean negated = NEGATION.contains(lower(previous));
            if (negated) subjectIndex--;
            while (subjectIndex >= 0 && TEMPORAL_ADVERBS.contains(lower(words.get(subjectIndex)))) subjectIndex--;
            String subject = subjectIndex >= 0 ? lower(words.get(subjectIndex)) : "";
            boolean explicitSubject = SINGULAR_SUBJECTS.contains(subject);
            boolean simpleNounSubject = subjectIndex == 1 && DETERMINERS.contains(lower(words.get(0)))
                && hasTag(words.get(1), tag -> tag.startsWith("NC") && tag.length() > 3 && tag.charAt(3) == 'S');
            var predicateWord = INTENSIFIERS.contains(lower(next)) ? after : next;
            var continuation = predicateWord == after && index + 3 < words.size() ? words.get(index + 3) :
                predicateWord == next ? after : null;
            boolean predicate = predicateWord != null && (PREDICATES.contains(lower(predicateWord))
                || hasTag(predicateWord, tag -> tag.startsWith("AQ") && tag.length() > 4 && tag.charAt(4) == 'S'))
                && !isNominalContinuation(continuation);

            boolean clauseSubject = subjectIndex < 0 || explicitSubject || simpleNounSubject
                || isPunctuation(words.get(subjectIndex));
            boolean continuous = hasTag(next, tag -> tag.startsWith("VMG") || tag.startsWith("VMP"));
            boolean state = predicate || continuous || LOCATIVE.contains(lower(next))
                || hasTag(next, tag -> tag.startsWith("Z")) || lower(next).matches("[0-9]+([,.][0-9]+)?%");
            if (word.equals("ta") && !current.getToken().equals("TA")
                    && ((clauseSubject && state)
                        || (index == 0 && (next == null || isPunctuation(next))))) {
                add(result, current, "tá", offset);
            } else if (word.equals("esta") && (predicate || continuous) && clauseSubject) {
                add(result, current, "está", offset);
            } else if (word.equals("e") && ((predicate && (negated || explicitSubject || simpleNounSubject))
                    || (negated && DEMONSTRATIVES.contains(lower(next))
                        && (subjectIndex < 0 || explicitSubject || simpleNounSubject || CLAUSE_LINKS.contains(subject))
                        && !isNominalContinuation(after) && !isFiniteVerb(after)))) {
                add(result, current, "é", offset);
            } else if (!current.getToken().equals(current.getToken().toUpperCase(Locale.ROOT))
                    && !hasTag(current, PortugueseContext::isNonVerbReading)) {
                String determiner = nounDeterminer(words, index, previous, next);
                boolean nounSlot = determiner != null || nounWithoutDeterminer(words, index, previous, next);
                if (nounSlot) {
                    String noun = accentNoun(checker, word, determiner);
                    if (noun != null) add(result, current, noun, offset);
                }
            }
        }
    }

    private static boolean isNonVerbReading(String tag) {
        return !tag.startsWith("VM") && !tag.startsWith("VA") && !tag.startsWith("VS")
            && !tag.startsWith("SENT_");
    }

    private static String nounDeterminer(List<AnalyzedTokenReadings> words, int index,
                                         AnalyzedTokenReadings previous, AnalyzedTokenReadings next) {
        String article = lower(previous);
        if (!DETERMINERS.contains(article)) return null;
        String continuation = lower(next);
        if (isFiniteVerb(next) || Set.of("esta", "e").contains(continuation)
                || NOUN_PREPOSITIONS.contains(continuation)) return article;
        // At a clause's beginning, a determiner can also introduce a standalone noun phrase.
        boolean clauseStart = index == 1 || (index > 1 && isPunctuation(words.get(index - 2)));
        return clauseStart && (next == null || isPunctuation(next)) ? article : null;
    }

    private static boolean nounWithoutDeterminer(List<AnalyzedTokenReadings> words, int index,
                                                 AnalyzedTokenReadings previous, AnalyzedTokenReadings next) {
        if (NOUN_PREPOSITIONS.contains(lower(previous))) return true;
        boolean endsPhrase = next == null || isPunctuation(next) || isFiniteVerb(next)
            || COORDINATORS.contains(lower(next)) || NOUN_PREPOSITIONS.contains(lower(next));
        if (!endsPhrase) return false;
        if (index >= 2 && COORDINATORS.contains(lower(previous))) {
            var coordinated = words.get(index - 2);
            return hasTag(coordinated, tag -> tag.startsWith("NC")) && !isFiniteVerb(coordinated);
        }
        return isFiniteVerb(previous) && !hasTag(previous, tag -> tag.startsWith("N"));
    }

    static boolean isPunctuation(AnalyzedTokenReadings word) {
        return hasTag(word, tag -> tag.startsWith("_PUNCT"));
    }

    private static String accentNoun(JLanguageTool checker, String word, String determiner) throws IOException {
        if (!word.matches("[a-z]{3,18}")) return null;
        char gender = determiner != null && FEMININE.contains(determiner) ? 'F' : 'M';
        char number = determiner != null && determiner.endsWith("s") ? 'P' : 'S';
        List<String> variants = new ArrayList<>();
        for (int index = 0; index < word.length(); index++) {
            String accents = VOWELS.get(word.charAt(index));
            if (accents == null) continue;
            for (int change = 0; change < accents.length(); change++) {
                variants.add(word.substring(0, index) + accents.charAt(change) + word.substring(index + 1));
            }
        }
        if (variants.isEmpty()) return null;
        String candidate = null;
        for (var reading : checker.getLanguage().getTagger().tag(variants)) {
            if (hasTag(reading, tag -> tag.startsWith("NC") && tag.length() > 3
                    && (determiner == null
                        || ((tag.charAt(2) == gender || tag.charAt(2) == 'C') && tag.charAt(3) == number)))) {
                if (candidate != null) return null;
                candidate = reading.getToken();
            }
        }
        return candidate;
    }

    private static boolean isFiniteVerb(AnalyzedTokenReadings word) {
        return hasTag(word, tag -> tag.startsWith("VM") && tag.length() > 2 && "ISM".indexOf(tag.charAt(2)) >= 0);
    }

    private static boolean isInfinitive(AnalyzedTokenReadings word) {
        return hasTag(word, tag -> tag.startsWith("VMN"));
    }

    private static boolean isNominalContinuation(AnalyzedTokenReadings word) {
        // A determiner/adjective/noun continuation can make the unaccented demonstrative valid.
        return hasTag(word, tag -> tag.startsWith("N") || tag.startsWith("AQ") || tag.startsWith("D"));
    }

    static boolean hasTag(AnalyzedTokenReadings word, Predicate<String> test) {
        return word != null && word.getReadings().stream()
            .anyMatch(reading -> reading.getPOSTag() != null && test.test(reading.getPOSTag()));
    }

    static String lower(AnalyzedTokenReadings word) {
        return word == null ? "" : word.getToken().toLowerCase(Locale.ROOT);
    }

    static void add(List<Edit> result, AnalyzedTokenReadings token, String replacement, int offset) {
        String original = token.getToken();
        if (original.equals(original.toUpperCase(Locale.ROOT))) replacement = replacement.toUpperCase(Locale.ROOT);
        else if (Character.isUpperCase(original.codePointAt(0))) {
            replacement = Character.toUpperCase(replacement.charAt(0)) + replacement.substring(1);
        }
        result.add(new Edit(offset + token.getStartPos(), offset + token.getEndPos(), List.of(replacement)));
    }
}
