//! A book's language as one short code, whatever a source called it.
//!
//! The twin of the app's `lib/data/language.dart`, with the same table: a test
//! in the app compares the two. Codes are ISO 639: two letters where a language
//! has them ("ro"), three where it does not ("grc" for Ancient Greek).

use std::collections::HashMap;
use std::sync::LazyLock;

/// One language a line: the code that is stored, every other code for it, then
/// after the `|` its names.
const LANGUAGES: &str = "\
aa aar|afar
ab abk|abkhazian
ae ave|avestan
af afr|afrikaans
ak aka|akan
am amh|amharic
an arg|aragonese
ar ara|arabic;العربية
as asm|assamese
av ava|avaric
ay aym|aymara
az aze|azerbaijani
ba bak|bashkir
be bel|belarusian;беларуская
bg bul|bulgarian;български
bh bih|bihari
bi bis|bislama
bm bam|bambara
bn ben|bengali
bo bod tib|tibetan
br bre|breton
bs bos|bosnian
ca cat|catalan;valencian;català
ce che|chechen
ch cha|chamorro
co cos|corsican
cr cre|cree
cs ces cze|czech;čeština;cestina
cu chu|church slavic;old slavonic;church slavonic;old bulgarian;old church slavonic
cv chv|chuvash
cy cym wel|welsh;cymraeg
da dan|danish;dansk
de deu ger|german;deutsch
dv div|divehi;dhivehi;maldivian
dz dzo|dzongkha
ee ewe|ewe
el ell gre|greek;modern greek;ελληνικά
en eng|english
eo epo|esperanto
es spa|spanish;castilian;español;espanol;castellano
et est|estonian;eesti
eu eus baq|basque;euskara
fa fas per|persian;فارسی;farsi
ff ful|fulah
fi fin|finnish;suomi
fj fij|fijian
fo fao|faroese
fr fra fre|french;français;francais
fy fry|western frisian
ga gle|irish;gaeilge
gd gla|gaelic;scottish gaelic
gl glg|galician;galego
gn grn|guarani
gu guj|gujarati
gv glv|manx
ha hau|hausa
he heb iw|hebrew;עברית
hi hin|hindi;हिन्दी
ho hmo|hiri motu
hr hrv scr|croatian;hrvatski
ht hat|haitian;haitian creole
hu hun|hungarian;magyar
hy hye arm|armenian
hz her|herero
ia ina|interlingua
id ind in|indonesian;bahasa indonesia
ie ile|interlingue;occidental
ig ibo|igbo
ii iii|sichuan yi;nuosu
ik ipk|inupiaq
io ido|ido
is isl ice|icelandic;íslenska
it ita|italian;italiano
iu iku|inuktitut
ja jpn|japanese;日本語
jv jav jw|javanese
ka kat geo|georgian
kg kon|kongo
ki kik|kikuyu;gikuyu
kj kua|kuanyama;kwanyama
kk kaz|kazakh
kl kal|kalaallisut;greenlandic
km khm|central khmer
kn kan|kannada
ko kor|korean;한국어
kr kau|kanuri
ks kas|kashmiri
ku kur|kurdish
kv kom|komi
kw cor|cornish
ky kir|kirghiz;kyrgyz
la lat|latin;latina
lb ltz|luxembourgish;letzeburgesch
lg lug|ganda
li lim|limburgan;limburger;limburgish
ln lin|lingala
lo lao|lao
lt lit|lithuanian;lietuvių
lu lub|luba-katanga
lv lav|latvian;latviešu
mg mlg|malagasy
mh mah|marshallese
mi mri mao|maori
mk mkd mac|macedonian;македонски
ml mal|malayalam
mn mon|mongolian
mr mar|marathi
ms msa may|malay
mt mlt|maltese
my mya bur|burmese
na nau|nauru
nd nde|ndebele, north;north ndebele
ne nep|nepali
ng ndo|ndonga
nl nld dut|dutch;flemish;nederlands
nn nno|norwegian nynorsk;nynorsk, norwegian
no nor nob nb|norwegian;norwegian bokmål;bokmål;norsk;norsk bokmål
nr nbl|ndebele, south;south ndebele
nv nav|navajo;navaho
ny nya|chichewa;chewa;nyanja
oc oci|provençal
oj oji|ojibwa
om orm|oromo
or ori|oriya
os oss|ossetian;ossetic
pa pan|panjabi;punjabi
pi pli|pali
pl pol|polish;polski
ps pus|pushto;pashto
pt por|portuguese;português;portugues
qu que|quechua
rm roh|romansh
rn run|rundi
ro ron rum mol mo|romanian;moldavian;moldovan;română;romana;romaneste;românește
ru rus|russian;русский
rw kin|kinyarwanda
sa san|sanskrit
sc srd|sardinian
sd snd|sindhi
se sme|northern sami
sg sag|sango
si sin|sinhala;sinhalese
sk slk slo|slovak;slovenčina
sl slv|slovenian;slovenščina
sm smo|samoan
sn sna|shona
so som|somali
sq sqi alb|albanian;shqip
sr srp scc|serbian;srpski;српски
ss ssw|swati
st sot|sotho, southern
su sun|sundanese
sv swe|swedish;svenska
sw swa|swahili
ta tam|tamil
te tel|telugu
tg tgk|tajik
th tha|thai
ti tir|tigrinya
tk tuk|turkmen
tl tgl|tagalog
tn tsn|tswana
to ton|tonga;tongan
tr tur|turkish;türkçe;turkce
ts tso|tsonga
tt tat|tatar
tw twi|twi
ty tah|tahitian
ug uig|uighur;uyghur
uk ukr|ukrainian;українська
ur urd|urdu
uz uzb|uzbek
ve ven|venda
vi vie|vietnamese;tiếng việt
vo vol|volapük
wa wln|walloon
wo wol|wolof
xh xho|xhosa
yi yid ji|yiddish
yo yor|yoruba
za zha|zhuang;chuang
zh zho chi cmn|chinese;中文
zu zul|zulu
";

/// Languages with no two-letter code.
const THREE_LETTERS: &str = "\
ace ach ada ady afh ain akk ale alt ang anp arc arn arp arw ast awa bal ban
bas bej bem bho bik bin bla bnt bra bua bug byn cad car ceb chb chg chk chm
chn cho chp chr chy cnr cop cpe cpf cpp crh crp csb dak dar del den dgr din
doi dsb dua dum dyu efi egy eka elx enm ewo fan fat fil fon frm fro frr frs
fur gaa gay gba gez gil gmh goh gon gor got grb grc gsw gwi hai haw hil hit
hmn hsb hup iba ilo inh jbo jpr jrb kaa kab kac kam kaw kbd kha kho kmb kok
kos kpe krc krl kru kum kut lad lah lam lez lol loz lua lui lun luo lus mad
mag mai mak man mas mdf mdr men mga mic min mnc mni moh mos mus mwl mwr myv
nap nds new nia niu nog non nqo nso nwc nym nyn nyo nzi osa ota pag pal pam
pap pau peo phn pon pro raj rap rar rom rup sad sah sai sam sas sat scn sco
sel sga shn sid sma smj smn sms snk sog srn srr suk sus sux syc syr tem ter
tet tig tiv tkl tlh tli tmh tog tpi tsi tum tvl tyv udm uga umb vai vot wal
war was xal yao yap zap zbl zen zgh zun zza
";

static CODES: LazyLock<HashMap<&str, &str>> = LazyLock::new(|| {
    let mut codes = HashMap::new();
    for line in LANGUAGES.lines() {
        let (all, names) = line.split_once('|').unwrap_or((line, ""));
        let code = all.split(' ').next().unwrap_or(all);
        for word in all.split(' ').chain(names.split(';')) {
            codes.insert(word, code);
        }
    }
    for code in THREE_LETTERS.split_whitespace() {
        codes.insert(code, code);
    }
    codes
});

/// The code for what a file, a catalogue or a person wrote: a tag ("en-US"), a
/// library's three letters ("rum"), an Open Library key ("/languages/rum"), or
/// the name in English or in the language itself. Of several, the first.
///
/// `None` for anything else, which includes the codes for "unknown" and "many".
pub fn language_code(text: &str) -> Option<String> {
    let text = text.trim().to_lowercase();
    let text = text.strip_prefix("/languages/").unwrap_or(&text).trim();
    let known = |word: &str| CODES.get(word).map(|code| code.to_string());
    known(text).or_else(|| {
        let first = text.split([',', ';', '(', '/']).next().unwrap_or("").trim();
        known(first).or_else(|| {
            // A tag's language comes before its script and region.
            let tag = first.split(['-', '_']).next().unwrap_or("");
            matches!(tag.len(), 2 | 3).then(|| known(tag)).flatten()
        })
    })
}

/// The first of `texts` that names a language, for a record that says it
/// several ways.
pub fn first_language<S: AsRef<str>>(texts: impl IntoIterator<Item = S>) -> Option<String> {
    texts.into_iter().find_map(|t| language_code(t.as_ref()))
}

/// The one language in `texts`, or `None` when they name several: a work's
/// record lists every language it was ever printed in.
pub fn only_language<S: AsRef<str>>(texts: impl IntoIterator<Item = S>) -> Option<String> {
    let mut codes = texts.into_iter().map(|t| language_code(t.as_ref()));
    let first = codes.next()??;
    codes
        .all(|other| other.as_ref() == Some(&first))
        .then_some(first)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_way_of_saying_it_gives_one_code() {
        for (said, code) in [
            ("ro", "ro"),
            ("ro-RO", "ro"),
            ("pt_BR", "pt"),
            ("zh-Hant-TW", "zh"),
            ("rum", "ro"),
            ("ron", "ro"),
            ("/languages/rum", "ro"),
            (" ENG ", "en"),
            ("English", "en"),
            ("English (US)", "en"),
            ("Română", "ro"),
            ("Dutch; Flemish", "nl"),
            ("en, fr", "en"),
            ("nob", "no"),
            ("iw", "he"),
            ("grc", "grc"),
        ] {
            assert_eq!(language_code(said).as_deref(), Some(code), "{said}");
        }
    }

    #[test]
    fn what_names_no_language_gives_none() {
        for said in [
            "",
            " ",
            "und",
            "mul",
            "zxx",
            "|||",
            "xx",
            "qqq",
            "none",
            "unknown",
            "9780441013593",
        ] {
            assert_eq!(language_code(said), None, "{said}");
        }
    }

    #[test]
    fn a_work_in_many_languages_says_nothing() {
        assert_eq!(only_language(["rum"]).as_deref(), Some("ro"));
        assert_eq!(only_language(["rum", "ron"]).as_deref(), Some("ro"));
        assert_eq!(only_language(["eng", "rum"]), None);
        assert_eq!(only_language(["eng", "und"]), None);
        assert_eq!(only_language(Vec::<String>::new()), None);
        assert_eq!(first_language(["|||", "dut", "eng"]).as_deref(), Some("nl"));
    }
}
