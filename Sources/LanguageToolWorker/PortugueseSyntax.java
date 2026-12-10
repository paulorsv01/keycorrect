import java.io.IOException;
import java.util.*;
import java.util.function.Predicate;
import java.util.function.UnaryOperator;
import org.languagetool.AnalyzedTokenReadings;
import org.languagetool.JLanguageTool;

final class PortugueseSyntax {
    record SubjectNoun(int start, int end, char gender, char quantity) {
        List<String> compatible(JLanguageTool checker, List<String> replacements) throws IOException {
            var readings = checker.getLanguage().getTagger().tag(replacements);
            var nouns = readings.stream().filter(token -> has(token, tag -> tag.startsWith("NC")
                && (number(tag, 2, gender) || number(tag, 2, 'C')) && number(tag, 3, quantity)))
                .map(AnalyzedTokenReadings::getToken).distinct().toList();
            return nouns.isEmpty() ? replacements : nouns;
        }
    }

    private static final Set<String> INTENSIFIERS = Set.of("muito", "pouco", "bastante", "demais", "realmente", "tão");
    private static final Set<String> COPULAS = Set.of("ser", "estar", "ficar", "parecer");
    private static final Set<String> ASKING = Set.of("saber", "entender", "explicar", "perguntar", "descobrir");
    private static final Set<String> LOCUTIONS = Set.of("espera", "procura", "disposição");
    private static final Set<String> DE_COMPLEMENTS = Set.of("de", "do", "da", "dos", "das", "dele", "dela", "deles", "delas");
    private static final Set<String> TEMPORAL_STARTERS = Set.of("quando", "se");
    private static final Set<String> TEMPORAL_CONTINUATIONS = Set.of("cedo", "tarde", "de");
    private static final Set<String> NONFINITE = Set.of("VMN", "VMG", "VMP", "VAN", "VAG", "VAP", "VSN", "VSG", "VSP");
    private static final Map<String, String> IMPERSONAL_HAVER = Map.of(
        "houveram", "houve", "haviam", "havia", "haverão", "haverá", "haveriam", "haveria", "hajam", "haja"
    );

    static void review(JLanguageTool checker, List<AnalyzedTokenReadings> words, int offset,
                       List<PortugueseContext.Edit> edits,
                       List<PortugueseContext.ProtectedWord> protectedWords,
                       List<SubjectNoun> subjectNouns) throws IOException {
        if (words.isEmpty()) return;
        var noun = subjectNoun(words, offset);
        if (noun != null) subjectNouns.add(noun);
        subjectAgreement(checker, words, offset, edits);
        for (int i = 0; i < words.size(); i++) {
            var token = words.get(i);
            var before = at(words, i - 1);
            var after = at(words, i + 1);
            var following = at(words, i + 2);
            switch (word(token)) {
                case "falta" -> {
                    if (hasLemma(before, "fazer")) {
                        protectedWords.add(new PortugueseContext.ProtectedWord(
                            offset + token.getStartPos(), offset + token.getEndPos(), token.getToken()));
                    }
                }
                case "amanha" -> {
                    boolean afterVerb = has(before, tag -> isFinite(tag) || isNonfinite(tag))
                        && (after == null || punctuation(after) || TEMPORAL_CONTINUATIONS.contains(word(after)));
                    boolean beforeClause = i == 0 && TEMPORAL_STARTERS.contains(word(after))
                        && words.subList(2, words.size()).stream().anyMatch(part -> has(part, PortugueseSyntax::isFinite));
                    if ((afterVerb || beforeClause) && !token.getToken().equals("AMANHA")) {
                        PortugueseContext.add(edits, token, "amanhã", offset);
                    }
                }
                case "porque" -> {
                    if (isInterrogative(words, i)) PortugueseContext.add(edits, token, "por que", offset);
                }
                case "a" -> {
                    boolean locution = LOCUTIONS.contains(word(after)) && DE_COMPLEMENTS.contains(word(following))
                        && (hasLemma(before, "estar") || hasLemma(before, "ficar"));
                    boolean reflexive = hasLemma(before, "referir") && word(at(words, i - 2)).equals("se")
                        && has(after, tag -> tag.startsWith("NCF") && number(tag, 3, 'S'));
                    if (locution || reflexive) PortugueseContext.add(edits, token, "à", offset);
                }
                default -> {
                    String singular = IMPERSONAL_HAVER.get(word(token));
                    if (singular != null && (i == 0 || punctuation(before)
                            || (i == 1 && has(before, tag -> tag.startsWith("R"))))
                            && has(after, tag -> tag.startsWith("NC") || tag.startsWith("D") || tag.startsWith("Z"))
                            && !has(after, PortugueseSyntax::isNonfinite)) {
                        PortugueseContext.add(edits, token, singular, offset);
                    }
                }
            }
        }
    }

    private static SubjectNoun subjectNoun(List<AnalyzedTokenReadings> words, int offset) {
        var head = at(words, 1);
        if (head == null || has(head, tag -> true)
                || !head.getToken().codePoints().allMatch(Character::isLowerCase)
                || !has(at(words, 2), PortugueseSyntax::isThirdPersonVerb)) return null;
        for (var reading : words.get(0).getReadings()) {
            String tag = reading.getPOSTag();
            if (tag != null && tag.startsWith("DA") && tag.length() > 4) {
                return new SubjectNoun(offset + head.getStartPos(), offset + head.getEndPos(), tag.charAt(3), tag.charAt(4));
            }
        }
        return null;
    }

    private static void subjectAgreement(JLanguageTool checker, List<AnalyzedTokenReadings> words,
                                         int offset, List<PortugueseContext.Edit> edits) throws IOException {
        var first = words.get(0);
        var head = at(words, 1);
        boolean pluralDeterminer = has(first, tag -> tag.startsWith("D") && number(tag, 4, 'P'));
        boolean subjectPronoun = has(first, tag -> tag.startsWith("PP3") && number(tag, 5, 'N'));
        boolean directPluralSubject = pluralDeterminer && has(head, tag -> tag.startsWith("NC") && number(tag, 3, 'P'));
        boolean coordinated = subjectPronoun && word(head).equals("e")
            && has(at(words, 2), tag -> tag.startsWith("D"))
            && has(at(words, 3), tag -> tag.startsWith("NC"));

        int endOfSubject = coordinated ? 4 : subjectPronoun ? 1 : 2;
        if (pluralDeterminer && has(at(words, 2), tag -> tag.startsWith("AQ") && number(tag, 4, 'P'))) {
            endOfSubject = 3;
        }
        if (word(at(words, endOfSubject)).equals("não")) endOfSubject++;
        var verb = at(words, endOfSubject);
        if (!has(verb, PortugueseSyntax::isThirdPersonVerb)
                || (hasLemma(verb, "parecer") && word(at(words, endOfSubject + 1)).equals("que"))) return;

        boolean pluralPronoun = subjectPronoun && has(first, tag -> tag.startsWith("PP3") && number(tag, 4, 'P'));
        boolean pluralVerb = has(verb, tag -> isThirdPersonVerb(tag) && number(tag, 5, 'P'));
        if (pluralDeterminer && pluralVerb) {
            inflect(checker, head, tag -> tag.startsWith("NC") && tag.length() > 3,
                tag -> replaceFeature(tag, 3, 'P'), offset, edits);
        }
        if (!(directPluralSubject || pluralPronoun || coordinated)) return;
        if (!pluralVerb) {
            inflect(checker, verb, PortugueseSyntax::isThirdPersonVerb,
                tag -> replaceFeature(tag, 5, 'P'), offset, edits);
        }
        if (verb.getReadings().stream().anyMatch(reading -> reading.getLemma() != null && COPULAS.contains(reading.getLemma()))) {
            int predicate = endOfSubject + 1;
            if (INTENSIFIERS.contains(word(at(words, predicate)))) predicate++;
            if (!has(at(words, predicate + 1), tag -> tag.startsWith("N"))) {
                boolean feminineSubject = has(first, tag -> (tag.startsWith("D") || tag.startsWith("PP3")) && number(tag, 3, 'F'));
                if (coordinated) feminineSubject &= has(at(words, 2), tag -> tag.startsWith("D") && number(tag, 3, 'F'));
                char gender = feminineSubject ? 'F' : 'M';
                inflect(checker, at(words, predicate), tag -> tag.startsWith("AQ") && tag.length() > 4,
                    tag -> replaceFeature(number(tag, 3, 'C') ? tag : replaceFeature(tag, 3, gender), 4, 'P'), offset, edits);
            }
        }
    }

    private static void inflect(JLanguageTool checker, AnalyzedTokenReadings token, Predicate<String> category,
                                UnaryOperator<String> targetTag, int offset, List<PortugueseContext.Edit> edits) throws IOException {
        if (token == null || has(token, tag -> category.test(tag) && targetTag.apply(tag).equals(tag))) return;
        Set<String> replacements = new HashSet<>();
        for (var reading : token.getReadings()) {
            String tag = reading.getPOSTag();
            if (tag == null || !category.test(tag)) continue;
            Collections.addAll(replacements, checker.getLanguage().getSynthesizer().synthesize(reading, targetTag.apply(tag)));
        }
        replacements.remove(word(token));
        if (replacements.size() == 1) {
            PortugueseContext.add(edits, token, replacements.iterator().next(), offset);
        }
    }

    private static boolean isInterrogative(List<AnalyzedTokenReadings> words, int index) {
        boolean hasClause = has(at(words, index + 1), tag -> tag.startsWith("PP") || isFinite(tag));
        if (!hasClause) return false;
        if (index == 0) {
            if (!word(words.get(words.size() - 1)).equals("?")) return false;
            for (int i = 1; i < words.size(); i++) {
                if (word(words.get(i)).equals(",")) {
                    return i == words.size() - 3 && has(words.get(i + 1), tag -> tag.startsWith("NP"));
                }
            }
            return true;
        }
        var before = at(words, index - 1);
        return word(at(words, index - 2)).equals("não")
            && before.getReadings().stream().anyMatch(reading -> reading.getLemma() != null && ASKING.contains(reading.getLemma()));
    }

    private static boolean isFinite(String tag) {
        return tag.length() > 5 && tag.charAt(0) == 'V' && "IS".indexOf(tag.charAt(2)) >= 0;
    }

    private static boolean isThirdPersonVerb(String tag) {
        return isFinite(tag) && number(tag, 4, '3');
    }

    private static boolean isNonfinite(String tag) {
        return tag.length() >= 3 && NONFINITE.contains(tag.substring(0, 3));
    }

    private static String replaceFeature(String tag, int index, char value) {
        return tag.substring(0, index) + value + tag.substring(index + 1);
    }

    private static boolean number(String tag, int index, char value) {
        return tag.length() > index && tag.charAt(index) == value;
    }

    private static boolean hasLemma(AnalyzedTokenReadings token, String lemma) {
        return token != null && token.getReadings().stream().anyMatch(reading -> lemma.equals(reading.getLemma()));
    }

    private static AnalyzedTokenReadings at(List<AnalyzedTokenReadings> words, int index) {
        return index >= 0 && index < words.size() ? words.get(index) : null;
    }

    private static String word(AnalyzedTokenReadings token) {
        return PortugueseContext.lower(token);
    }

    private static boolean has(AnalyzedTokenReadings token, Predicate<String> predicate) {
        return PortugueseContext.hasTag(token, predicate);
    }

    private static boolean punctuation(AnalyzedTokenReadings token) {
        return token != null && PortugueseContext.isPunctuation(token);
    }
}
