import com.google.gson.Gson;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.ArrayList;
import java.util.List;
import org.languagetool.JLanguageTool;
import org.languagetool.Languages;
import org.languagetool.rules.ITSIssueType;

public final class KeyCorrectGrammar {
    private record Suggestion(int start, int end, List<String> replacements, boolean spelling) {}

    public static void main(String[] args) throws IOException {
        PrintStream protocol = System.out;
        // Libraries can print diagnostics. Keep the private pipe reserved for replies.
        System.setOut(System.err);
        var checker = new JLanguageTool(Languages.getLanguageForShortCode("pt-BR"));
        var gson = new Gson();
        try (var input = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8))) {
            for (String line; (line = input.readLine()) != null;) {
                try {
                    String text = new String(Base64.getDecoder().decode(line), StandardCharsets.UTF_8);
                    if (text.length() > 1024) {
                        protocol.println("[]");
                        continue;
                    }
                    var matches = new ArrayList<Suggestion>();
                    var context = PortugueseContext.review(checker, text);
                    for (var edit : context.edits()) {
                        matches.add(new Suggestion(edit.start(), edit.end(), edit.replacements(), false));
                    }
                    for (var match : checker.check(text)) {
                        var rule = match.getRule();
                        var issue = rule.getLocQualityIssueType();
                        var replacements = match.getSuggestedReplacements();
                        if (replacements.isEmpty() || issue == ITSIssueType.Style || issue == ITSIssueType.Register
                                || rule.getId().equals("ABREVIATIONS_PUNCTUATION")) continue;
                        int start = match.getFromPos();
                        int end = match.getToPos();
                        boolean spelling = rule.isDictionaryBasedSpellingRule();
                        if (spelling) {
                            replacements = context.rankSubjectSpelling(checker, start, end, replacements);
                        } else if (rule.getCategory().getId().toString().equals("CONFUSED_WORDS")
                                || rule.getId().equals("DIACRITICS") || rule.getId().equals("NON_IMPERSONAL_VERBS")) {
                            replacements = replacements.stream().filter(value -> context.preservesWords(start, end, value)).toList();
                        }
                        if (!replacements.isEmpty()) matches.add(new Suggestion(start, end, replacements, spelling));
                    }
                    protocol.println(gson.toJson(matches));
                } catch (Exception error) {
                    // Never write a draft or an exception containing the draft to a log.
                    protocol.println("[]");
                }
            }
        }
    }
}
