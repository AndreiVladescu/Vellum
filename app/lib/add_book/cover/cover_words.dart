/// The word lists behind `cover_text.dart`. Everything here is folded the way
/// [foldText] folds: lower case, no diacritics.
library;

const _folds = <String, String>{
  'a': 'àáâãäåāăą', 'c': 'çćĉċč', 'd': 'ďđð', 'e': 'èéêëēĕėęě', //
  'g': 'ĝğġģ', 'h': 'ĥħ', 'i': 'ìíîïĩīĭįı', 'j': 'ĵ', 'k': 'ķ',
  'l': 'ĺļľŀł', 'n': 'ñńņňŋ', 'o': 'òóôõöøōŏő', 'r': 'ŕŗř',
  's': 'śŝşšș', 't': 'ţťŧț', 'u': 'ùúûüũūŭůűų', 'w': 'ŵ', 'y': 'ýÿŷ',
  'z': 'źżž', 'ae': 'æ', 'oe': 'œ', 'ss': 'ß', "'": '’‘ʼ`´',
};

final Map<String, String> _foldOf = {
  for (final e in _folds.entries)
    for (final c in e.value.split('')) c: e.key,
};

/// Lower case, without diacritics or the curly apostrophe. A combining mark
/// (`s` + U+0326) is dropped too, so both spellings of a letter fold alike.
String foldText(String text) {
  final out = StringBuffer();
  for (final rune in text.toLowerCase().runes) {
    if (rune >= 0x300 && rune <= 0x36f) continue;
    final char = String.fromCharCode(rune);
    out.write(_foldOf[char] ?? char);
  }
  return out.toString();
}

Set<String> _words(String list) => list.trim().split(RegExp(r'\s+')).toSet();

/// Articles, prepositions and the like: words a person's name does not contain,
/// and which stay in lower case inside a title.
final functionWords = _words('''
  the a an and of in on at to for from with by or but nor as is are was be it
  its my your his her our their this that all we you he she they i not no who
  what when where why how into over under after before about
  si sau in din de la cu pe un o unui unei al ale ai lui ce este e sunt nu mai
  pentru despre intre prin fara spre sub dupa care cum cand cel cea cei cele
  sa se va fi dintre catre altfel
  le les des du et dans sur une pour sans au aux est qui que ou ne pas
  der die das und im am den dem des ein eine einer eines mit von zu zum zur
  auf aus fur uber nur ist nicht
  el los las y en con por para sin una unos del es
  il lo gli uno e di della dello dei delle nel nella con per non che
''');

/// What the next line of a title starts with when it only continues the one
/// above.
final linkWords = _words('''
  and of in on at to for from with or
  si sau in din cu pe lui al ale ai
  et du des sur dans und im vom von zum zur y e del con per nel nella
''');

/// The function words that stay small in an English title: not "Is" or "Its".
final minorWords = functionWords.difference(_words('''
  is are was be it its my your his her our their this that all we you he she
  they i not no who what when where why how over under after before about ne
'''));

/// Words that say which language a title is in; only used to choose between
/// "Every Word a Capital" and "First word only".
final sentenceCaseWords = _words('''
  si din cu pe unui unei lui ce este sunt nu mai pentru despre intre prin fara
  catre cel cea cei cele care cand
  les des du et dans sur une pour sans aux est qui
  el los las con por para sin
  il gli della dello dei delle nel nella per non che di
''');

/// Small words that are part of a surname: Simone **de** Beauvoir.
final nameParticles = _words(
    'de da di del della der den van von la le du dos das al el bin ibn ten ter y');

/// How an author is announced: "by X", "de X".
final byWords = _words('by de von par di por von');

/// What joins two authors.
final andWords = _words('and si et und y e & with cu');

/// Publishers and imprints, matched against a **whole line** only, and one that
/// is not the largest: "Univers" in small type is a publisher, "Universul
/// muzicii" and a large FISCHER are not.
final publishers = {
  for (final name in '''
humanitas|humanitas fiction|humanitas bucuresti|bucuresti|chisinau|polirom|junior polirom|nemira
rao|rao class|litera|litera international|international|corint|corint junior|trei|editura trei|paralela 45|cartea romaneasca
univers|minerva|albatros|art|grupul editorial art|arthur|curtea veche
curtea veche publishing|teora|adevarul|jurnalul national|leda|vivaldi
tritonic|herald|niculescu|aramis|gama|cartier|cartea de buzunar|top 10+
clasici romani|biblioteca pentru toti|biblioteca scolarului|bpt|raftul denisei|seria de autor
militara|meridiane|dacia|junimea|facla|scrisul romanesc|andreas
young art|pandora m|publica|act si politon|booklet|storia|bookzone|lebada neagra
penguin|penguin books|penguin classics|puffin|vintage|vintage books|bloomsbury
picador|faber|faber and faber|harpercollins|harper|harper perennial|collins
random house|knopf|doubleday|viking|anchor books|ballantine|bantam|dell|crown
del rey|tor|orbit|gollancz|sf masterworks|scholastic|scribner|simon & schuster
pocket books|little brown|macmillan|pan|pan books|orion|headline|hodder
hodder & stoughton|canongate|oxford|oxford university press|signet|signet classics
cambridge university press|cambridge|wordsworth classics|everyman|abacus|virago
corgi|arrow|arrow books|black swan|transworld|granta|w. w. norton|norton|o'reilly
gallimard|folio|le livre de poche|livre de poche|flammarion|grasset|seuil
actes sud|hachette|pocket|10/18|albin michel|robert laffont|editions de minuit
diogenes|suhrkamp|fischer|rowohlt|rororo|dtv|reclam|insel|piper|ullstein|heyne
goldmann|dumont|hanser|kiepenheuer & witsch|knaur|luchterhand|btb
anagrama|alfaguara|planeta|debolsillo|tusquets|seix barral|catedra|alianza
alianza editorial|espasa|salamandra|mondadori|einaudi|feltrinelli|adelphi
bompiani|rizzoli|oscar mondadori|chic|panorama de narrativas|manga
'''
      .trim()
      .split(RegExp(r'[|\n]')))
    name.trim(),
};

/// A whole line that only says what kind of book it is.
final kindOfBook = RegExp(
    r'^(a |an |un |o |ein |eine |una |uno |mari |the )?'
    r'(novel|novels|roman|romans|romance|romane|memoir|thriller|poeme|poezii|'
    r'versuri|poems|stories|short stories|nuvele|povestiri|eseuri|essays|'
    r'teatru|novela|romanzo|erzahlung|erzahlungen|jurnal|biografie|biography|'
    r'fiction|nonfiction|literatura|proza|manual|dictionar)'
    r'( in cartoons| traduit.*| tradus.*)?$');

/// Where the publisher is, at the foot of a title page: "București - Chișinău".
final _places = 'bucuresti|chisinau|cluj(-napoca)?|iasi|timisoara|brasov|craiova|'
    'pitesti|sibiu|london|new york|paris|berlin|munchen|frankfurt( am main)?|'
    'hamburg|zurich|madrid|barcelona|milano|roma|oxford|cambridge|toronto|sydney';
final placeOfPublication =
    RegExp('^($_places)([ ,&·|/–—-]+(si |and )?($_places))+( \\d{4})?\$'
        '|^($_places)[ ,]+\\d{4}\$');

/// Anything a cover says about the book, rather than its name or its author.
/// Matched anywhere in the folded line.
final blurb = RegExp(
    r'best ?-?sell|new york times|sunday times|#1|\bno\. ?1\b|international best|'
    r'million|copies sold|copy best|vandut|exemplare|'
    r'translat|traducere|traducator|traduit|traduc|ubersetz|aus dem |tradu[cz]|'
    r'by the auth|author of|colaborare cu|autorul (cartii|romanului|bestseller)|autoarea (cartii|romanului)|'
    r'\bwinner|\bwinning|\baward|\bprize|premiul |premiat|shortlisted|longlisted|laureat|nobel|pulitzer|'
    r'motion picture|major film|netflix|oprah|book club|'
    r'foreword|introduction by|preface|prefata|postfata|cuvant inainte|afterword|'
    r'ilustratii|illustrat|coperta|copyright|©|all rights|\bisbn\b|'
    r'\beditura\b|\bediti[ae]\b|\bedition\b|\beditions\b|\bverlag\b|\beditorial\b|\bpublish|\bpress$|'
    r'\bcolecti[ae]\b|^seria\b|\bseries\b|^book (one|two|three|\d+)|^cartea (intai|a )|'
    r'^volum|^vol\.? ?[ivx\d]|^tomul|^band \d|'
    r'unabridged|public library|biblioteca (jud|muni|univ|cent)|checkout|renewals|'
    r'\bwww\.|https?:|\.(com|ro|org|net)\b|'
    r'published price|\boff$|classic of|the classic\b|masterpiece|capodoper|'
    r'liebesgeschichte|text integral|texte integral|uniunea compozitorilor');

/// "49,90 lei", "£5", "$12.99".
final price = RegExp(
    r'([£$€] ?\d)|(\d+([.,]\d{2})? ?(lei|ron|eur|usd|€|£|\$))', caseSensitive: false);

/// Common given names. A line that starts with one is far more likely to be the
/// author than any other two capitalised words, which is the only way to tell
/// "Gone Girl" from "Gillian Flynn" without looking the book up.
final givenNames = _words('''
  adela adina adrian adriana agatha agnes alan alain albert alberto aldous
  alec aleksandr alessandro alex alexander alexandra alexandre alexandru alexei
  alfred alice alina alison allen amanda amelia ana anais anatole anca andre
  andrea andreea andreas andrei andrew andrzej andy angela anita ann anna anne
  annie anthony antoine anton antonia antonio arnold art arthur astrid augustin
  aurel aurelia aureliu ayn barbara barry bart ben benjamin bernard bernhard
  bill bob bogdan boris brandon bram brian bruce bruno camelia camil carl carla
  carlo carlos carmen carol caroline cassandra catherine catalin catalina
  cecilia celeste cezar charles charlotte chimamanda chris christian christina
  christine christopher chuck ciprian claire clara claude claudia claudiu clive
  colin colleen constantin corina cormac cornel cornelia costin cristian
  cristina dale dan dana daniel daniela dante danielle dave david dean deborah
  delia dennis diana dino doina don donna dora doris dorin dorothy douglas
  duiliu dumitru edgar edith eduard edward elena eleanor elias elif elisabeth
  elizabeth ella emil emile emilia emily emma eric erich erika erin ernest
  ernst ethan eugen eugene eugenia eva evelyn ezra felix fernando filip florin
  florina franz francis francisco francois frank fred frederick friedrich
  fyodor feodor gabriel gabriela gabriele garth gellu geo george georges
  georgeta gheorghe gib gilbert gillian giovanni giuseppe gilles grace graham
  grigore guillaume gunter gustave guy hannah hans harlan harper haruki harry
  harriet heather heinrich helen henning henri henrik henry herbert herman
  hermann herta hilary holly homer honore horia horatiu howard hugh hugo ian
  ileana ilie ilinca immanuel ingrid ioan ioana ion ionel ira irina iris irvin
  irving isaac isabel isabella italo iulia iulian iuliu ivan jack jacques jacob
  jacqueline james jamie jan jane janet jared jason jaume javier jay jean jeff
  jeffrey jennifer jenny jeremy jerome jerry jesse jessica jhumpa jill jim joan
  joanna joanne jodi joe joel johann john johannes jon jonas jonathan jordan
  jorge jose joseph josephine joshua joyce juan judith jules julia julian julie
  julio karen karin karl kate katherine kathryn kathleen kathy kazuo keith ken
  kenneth kevin khaled kim kristin kurt lars larry laszlo laura lauren
  laurence laurentiu lavinia lee leigh leo leon leonard lev lewis lia liane
  lidia liliana lily linda lisa liu liviu livia lois louis louisa louise luca
  lucia lucian lucy ludwig luis luise madeline magda malcolm manuela marc
  marcel marcela marcus margaret maria marian mariana marie marin mario marius
  mark markus marta martha martin mary mateiu matei matt matthew maurice max
  maya mercedes michael michel michelle miguel mihai mihail mihaela mikhail
  mike milan mircea mirela mitch mo monica muriel nancy naomi natalia natalie
  nathan neal neil nelson nichita nicholas nick nicolae nicolas nicole nicoleta
  nikolai nina noah nora norman octavia octavian olga oliver olivia orhan orson
  oscar otilia ottessa ovid ovidiu pablo pamela pascal pat patricia patrick
  paul paula paulina paulo pearl percy per peter petre petru philip philippe
  philippa pierre primo rachel radu rainer raluca ray raymond rebecca reiner
  rene richard rick robert roberto robin rodica roger roland ron rosa roxana
  roy ruth ryan sadegh salley sally salman samuel sam sanda sandra sarah
  scott sean sebastian serban sergiu sharon sherman sidney sigmund simon simona
  simone sofia sofi sophie sorin stefan stefania stella stephen stephenie steve
  steven stieg stig stuart sue suzanne susan sven svetlana sylvia tana tara
  tatiana ted tennessee terry theodor theodore theresa thomas tiberiu tim
  timothy tina todd toader tom toni tony tracy traian truman tudor umberto
  ursula valentin valentina valeriu vasile veronica victor victoria vikram
  viorel viorica virgil virginia virginie vlad vladimir walter wassily wayne
  wendy wilhelm will william wolfgang yann yasunari yukio yuval zadie zaharia
  zoe francoise ionut cristea igor napoleon neville nevil nicola nora oksana paulo radmila rowan
  abraham ada adam alasdair aldo alejandro alejo alfonso ali alistair amor amos
  amy anatol angel angus ann-marie annabel arkady arturo ariel arundhati ashley
  ava beatrice beatrix belinda bella bernardine beth betty blake boualem brenda
  brent brit britt bryan byron candice carsten cecelia celia cesar chaim charlie
  chinua cixin clarice clarissa clemens colette colm conn cressida cynthia dalai
  damon danny daphne darren daria darwin debbie delphine denis derek desmond
  diane dimitrie dmitri dominic donald donato dorin douglas edmond edna edouard
  edwidge eiji elfriede elie eliza elliott eloisa emanuel emmanuel enid enrique
  erica erlend esther fannie federico ferenc fiona flannery ford frances
  francesca francine franklin frans fredrik fritz gail gary gaston gavin gerald
  gerard gerda geraldine giacomo gillian ginny gioconda giorgio glenn gloria
  gore gregory greg gretchen gustav gwendolyn halldor harlan harold hector
  heidi hella henrietta herve hiromi honore hubert ignazio imre ingeborg ingo
  isabelle ismail ivo jaroslav javier jeanette jeannette jens jo jodi jojo jonas
  josefina josephine joost jozsef junot jurgen justin kaouther karl katarina
  katrine kaveh kay kelly kent kerstin khalil kiran knut kobo laetitia lauren
  leila lena leo leonid leonora leopold leslie leymah lionel lisa lloyd lorrie
  louise lucinda luigi luiza lydia madeleine magdalena mahmoud marcello marco
  marge margery marguerite mariam marilynne marina marjane mathias matthias
  mattias maud maxim meg melissa merce mia michail mieko milena milton miranda
  mohsin moses naguib naoki naomi natsume neagu ned nadia nadine nick nikos
  nuala octave olive olivier orlando osamu oskar otto paolo patti pearl peggy
  penelope pepetela petra philipp phoebe pico raducu rafael rainbow ralph randy
  raphael rebecca renata rhys ricardo rita roald rob roberta rolf romain romulus
  ronald rosamund rose rudyard rumiko rupi rupert russell sabina salvador
  samantha samanta saul seamus sebastien selma shirley siegfried sigrid silvia
  sinclair siri slavoj stanislaw stefano stephan steen stig sue sun susanna
  suzy sybille tadeusz taiye tayari teju teresa terence thea thierry thornton
  toma tommy toshikazu tove trevor ulrich ulrike uwe val valerie vera vernor
  viet viktor vince vincent viola vivian vladislav wally walt wilbur wilkie
  willa wilfred winston wislawa witold wole xavier yaa yanis yasmina yoko yoshi
  yuri yvonne zora
''');

/// Names of countries and the like that keep their capital when an ALL CAPS
/// title is put into sentence case.
final properNouns = _words('''
  romania romaniei bucuresti bucurestiului transilvania moldova dunarea europa
  europei america franta germania anglia rusia italia spania grecia paris
  londra berlin roma viena istanbul dumnezeu iisus isus dracula paris france
  londres madrid securitatii
''');
