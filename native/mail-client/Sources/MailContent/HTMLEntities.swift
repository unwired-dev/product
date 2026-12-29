/// The named character references of the HTML standard. An entry is a value's scalars in
/// hexadecimal and its names; `!` marks a name that also stands without its semicolon.
let htmlEntities: [String: String] = {
  var entities: [String: String] = [:]
  entities.reserveCapacity(2300)
  for entry in table.split(separator: " ") {
    let parts = entry.split(separator: ":")
    var value = String.UnicodeScalarView()
    for code in parts[0].split(separator: "+") {
      value.append(Unicode.Scalar(UInt32(code, radix: 16)!)!)
    }
    for name in parts[1].split(separator: ",") {
      let legacy = name.last == "!"
      let name = legacy ? name.dropLast() : name
      entities[name + ";"] = String(value)
      if legacy { entities[String(name)] = String(value) }
    }
  }
  return entities
}()

private let table = """
  C6:AElig! 26:AMP!,amp! C1:Aacute! 102:Abreve C2:Acirc! 410:Acy 1D504:Afr C0:Agrave! 391:Alpha \
  100:Amacr 2A53:And 104:Aogon 1D538:Aopf 2061:ApplyFunction,af C5:Aring!,angst 1D49C:Ascr \
  2254:Assign,colone,coloneq C3:Atilde! C4:Auml! \
  2216:Backslash,setminus,setmn,smallsetminus,ssetmn 2AE7:Barv 2306:Barwed,doublebarwedge \
  411:Bcy 2235:Because,becaus,because 212C:Bernoullis,Bscr,bernou 392:Beta 1D505:Bfr 1D539:Bopf \
  2D8:Breve,breve 224E:Bumpeq,HumpDownHump,bump 427:CHcy A9:COPY!,copy! 106:Cacute 22D2:Cap \
  2145:CapitalDifferentialD,DD 212D:Cayleys,Cfr 10C:Ccaron C7:Ccedil! 108:Ccirc 2230:Cconint \
  10A:Cdot B8:Cedilla,cedil! B7:CenterDot,centerdot,middot! 3A7:Chi 2299:CircleDot,odot \
  2296:CircleMinus,ominus 2295:CirclePlus,oplus 2297:CircleTimes,otimes \
  2232:ClockwiseContourIntegral,cwconint 201D:CloseCurlyDoubleQuote,rdquo,rdquor \
  2019:CloseCurlyQuote,rsquo,rsquor 2237:Colon,Proportion 2A74:Colone 2261:Congruent,equiv \
  222F:Conint,DoubleContourIntegral 222E:ContourIntegral,conint,oint 2102:Copf,complexes \
  2210:Coproduct,coprod 2233:CounterClockwiseContourIntegral,awconint 2A2F:Cross 1D49E:Cscr \
  22D3:Cup 224D:CupCap,asympeq 2911:DDotrahd 402:DJcy 405:DScy 40F:DZcy 2021:Dagger,ddagger \
  21A1:Darr 2AE4:Dashv,DoubleLeftTee 10E:Dcaron 414:Dcy 2207:Del,nabla 394:Delta 1D507:Dfr \
  B4:DiacriticalAcute,acute! 2D9:DiacriticalDot,dot 2DD:DiacriticalDoubleAcute,dblac \
  60:DiacriticalGrave,grave 2DC:DiacriticalTilde,tilde 22C4:Diamond,diam,diamond \
  2146:DifferentialD,dd 1D53B:Dopf A8:Dot,DoubleDot,die,uml! 20DC:DotDot \
  2250:DotEqual,doteq,esdot 21D3:DoubleDownArrow,Downarrow,dArr \
  21D0:DoubleLeftArrow,Leftarrow,lArr 21D4:DoubleLeftRightArrow,Leftrightarrow,hArr,iff \
  27F8:DoubleLongLeftArrow,Longleftarrow,xlArr \
  27FA:DoubleLongLeftRightArrow,Longleftrightarrow,xhArr \
  27F9:DoubleLongRightArrow,Longrightarrow,xrArr 21D2:DoubleRightArrow,Implies,Rightarrow,rArr \
  22A8:DoubleRightTee,vDash 21D1:DoubleUpArrow,Uparrow,uArr \
  21D5:DoubleUpDownArrow,Updownarrow,vArr 2225:DoubleVerticalBar,par,parallel,shortparallel,spar \
  2193:DownArrow,ShortDownArrow,darr,downarrow 2913:DownArrowBar 21F5:DownArrowUpArrow,duarr \
  311:DownBreve 2950:DownLeftRightVector 295E:DownLeftTeeVector \
  21BD:DownLeftVector,leftharpoondown,lhard 2956:DownLeftVectorBar 295F:DownRightTeeVector \
  21C1:DownRightVector,rhard,rightharpoondown 2957:DownRightVectorBar 22A4:DownTee,top \
  21A7:DownTeeArrow,mapstodown 1D49F:Dscr 110:Dstrok 14A:ENG D0:ETH! C9:Eacute! 11A:Ecaron \
  CA:Ecirc! 42D:Ecy 116:Edot 1D508:Efr C8:Egrave! 2208:Element,in,isin,isinv 112:Emacr \
  25FB:EmptySmallSquare 25AB:EmptyVerySmallSquare 118:Eogon 1D53C:Eopf 395:Epsilon 2A75:Equal \
  2242:EqualTilde,eqsim,esim 21CC:Equilibrium,rightleftharpoons,rlhar 2130:Escr,expectation \
  2A73:Esim 397:Eta CB:Euml! 2203:Exists,exist 2147:ExponentialE,ee,exponentiale 424:Fcy \
  1D509:Ffr 25FC:FilledSmallSquare 25AA:FilledVerySmallSquare,blacksquare,squarf,squf 1D53D:Fopf \
  2200:ForAll,forall 2131:Fouriertrf,Fscr 403:GJcy 3E:GT!,gt! 393:Gamma 3DC:Gammad 11E:Gbreve \
  122:Gcedil 11C:Gcirc 413:Gcy 120:Gdot 1D50A:Gfr 22D9:Gg,ggg 1D53E:Gopf \
  2265:GreaterEqual,ge,geq 22DB:GreaterEqualLess,gel,gtreqless 2267:GreaterFullEqual,gE,geqq \
  2AA2:GreaterGreater 2277:GreaterLess,gl,gtrless 2A7E:GreaterSlantEqual,geqslant,ges \
  2273:GreaterTilde,gsim,gtrsim 1D4A2:Gscr 226B:Gt,NestedGreaterGreater,gg 42A:HARDcy \
  2C7:Hacek,caron 5E:Hat 124:Hcirc 210C:Hfr,Poincareplane 210B:HilbertSpace,Hscr,hamilt \
  210D:Hopf,quaternions 2500:HorizontalLine,boxh 126:Hstrok 224F:HumpEqual,bumpe,bumpeq 415:IEcy \
  132:IJlig 401:IOcy CD:Iacute! CE:Icirc! 418:Icy 130:Idot 2111:Ifr,Im,image,imagpart CC:Igrave! \
  12A:Imacr 2148:ImaginaryI,ii 222C:Int 222B:Integral,int 22C2:Intersection,bigcap,xcap \
  2063:InvisibleComma,ic 2062:InvisibleTimes,it 12E:Iogon 1D540:Iopf 399:Iota 2110:Iscr,imagline \
  128:Itilde 406:Iukcy CF:Iuml! 134:Jcirc 419:Jcy 1D50D:Jfr 1D541:Jopf 1D4A5:Jscr 408:Jsercy \
  404:Jukcy 425:KHcy 40C:KJcy 39A:Kappa 136:Kcedil 41A:Kcy 1D50E:Kfr 1D542:Kopf 1D4A6:Kscr \
  409:LJcy 3C:LT!,lt! 139:Lacute 39B:Lambda 27EA:Lang 2112:Laplacetrf,Lscr,lagran \
  219E:Larr,twoheadleftarrow 13D:Lcaron 13B:Lcedil 41B:Lcy 27E8:LeftAngleBracket,lang,langle \
  2190:LeftArrow,ShortLeftArrow,larr,leftarrow,slarr 21E4:LeftArrowBar,larrb \
  21C6:LeftArrowRightArrow,leftrightarrows,lrarr 2308:LeftCeiling,lceil \
  27E6:LeftDoubleBracket,lobrk 2961:LeftDownTeeVector 21C3:LeftDownVector,dharl,downharpoonleft \
  2959:LeftDownVectorBar 230A:LeftFloor,lfloor 2194:LeftRightArrow,harr,leftrightarrow \
  294E:LeftRightVector 22A3:LeftTee,dashv 21A4:LeftTeeArrow,mapstoleft 295A:LeftTeeVector \
  22B2:LeftTriangle,vartriangleleft,vltri 29CF:LeftTriangleBar \
  22B4:LeftTriangleEqual,ltrie,trianglelefteq 2951:LeftUpDownVector 2960:LeftUpTeeVector \
  21BF:LeftUpVector,uharl,upharpoonleft 2958:LeftUpVectorBar 21BC:LeftVector,leftharpoonup,lharu \
  2952:LeftVectorBar 22DA:LessEqualGreater,leg,lesseqgtr 2266:LessFullEqual,lE,leqq \
  2276:LessGreater,lessgtr,lg 2AA1:LessLess 2A7D:LessSlantEqual,leqslant,les \
  2272:LessTilde,lesssim,lsim 1D50F:Lfr 22D8:Ll 21DA:Lleftarrow,lAarr 13F:Lmidot \
  27F5:LongLeftArrow,longleftarrow,xlarr 27F7:LongLeftRightArrow,longleftrightarrow,xharr \
  27F6:LongRightArrow,longrightarrow,xrarr 1D543:Lopf 2199:LowerLeftArrow,swarr,swarrow \
  2198:LowerRightArrow,searr,searrow 21B0:Lsh,lsh 141:Lstrok 226A:Lt,NestedLessLess,ll 2905:Map \
  41C:Mcy 205F:MediumSpace 2133:Mellintrf,Mscr,phmmat 1D510:Mfr 2213:MinusPlus,mnplus,mp \
  1D544:Mopf 39C:Mu 40A:NJcy 143:Nacute 147:Ncaron 145:Ncedil 41D:Ncy \
  200B:NegativeMediumSpace,NegativeThickSpace,NegativeThinSpace,NegativeVeryThinSpace,ZeroWidthSpace \
  A:NewLine 1D511:Nfr 2060:NoBreak A0:NonBreakingSpace,nbsp! 2115:Nopf,naturals 2AEC:Not \
  2262:NotCongruent,nequiv 226D:NotCupCap \
  2226:NotDoubleVerticalBar,npar,nparallel,nshortparallel,nspar 2209:NotElement,notin,notinva \
  2260:NotEqual,ne 2242+338:NotEqualTilde,nesim 2204:NotExists,nexist,nexists \
  226F:NotGreater,ngt,ngtr 2271:NotGreaterEqual,nge,ngeq 2267+338:NotGreaterFullEqual,ngE,ngeqq \
  226B+338:NotGreaterGreater,nGtv 2279:NotGreaterLess,ntgl \
  2A7E+338:NotGreaterSlantEqual,ngeqslant,nges 2275:NotGreaterTilde,ngsim \
  224E+338:NotHumpDownHump,nbump 224F+338:NotHumpEqual,nbumpe \
  22EA:NotLeftTriangle,nltri,ntriangleleft 29CF+338:NotLeftTriangleBar \
  22EC:NotLeftTriangleEqual,nltrie,ntrianglelefteq 226E:NotLess,nless,nlt \
  2270:NotLessEqual,nle,nleq 2278:NotLessGreater,ntlg 226A+338:NotLessLess,nLtv \
  2A7D+338:NotLessSlantEqual,nleqslant,nles 2274:NotLessTilde,nlsim \
  2AA2+338:NotNestedGreaterGreater 2AA1+338:NotNestedLessLess 2280:NotPrecedes,npr,nprec \
  2AAF+338:NotPrecedesEqual,npre,npreceq 22E0:NotPrecedesSlantEqual,nprcue \
  220C:NotReverseElement,notni,notniva 22EB:NotRightTriangle,nrtri,ntriangleright \
  29D0+338:NotRightTriangleBar 22ED:NotRightTriangleEqual,nrtrie,ntrianglerighteq \
  228F+338:NotSquareSubset 22E2:NotSquareSubsetEqual,nsqsube 2290+338:NotSquareSuperset \
  22E3:NotSquareSupersetEqual,nsqsupe 2282+20D2:NotSubset,nsubset,vnsub \
  2288:NotSubsetEqual,nsube,nsubseteq 2281:NotSucceeds,nsc,nsucc \
  2AB0+338:NotSucceedsEqual,nsce,nsucceq 22E1:NotSucceedsSlantEqual,nsccue \
  227F+338:NotSucceedsTilde 2283+20D2:NotSuperset,nsupset,vnsup \
  2289:NotSupersetEqual,nsupe,nsupseteq 2241:NotTilde,nsim 2244:NotTildeEqual,nsime,nsimeq \
  2247:NotTildeFullEqual,ncong 2249:NotTildeTilde,nap,napprox \
  2224:NotVerticalBar,nmid,nshortmid,nsmid 1D4A9:Nscr D1:Ntilde! 39D:Nu 152:OElig D3:Oacute! \
  D4:Ocirc! 41E:Ocy 150:Odblac 1D512:Ofr D2:Ograve! 14C:Omacr 3A9:Omega,ohm 39F:Omicron \
  1D546:Oopf 201C:OpenCurlyDoubleQuote,ldquo 2018:OpenCurlyQuote,lsquo 2A54:Or 1D4AA:Oscr \
  D8:Oslash! D5:Otilde! 2A37:Otimes D6:Ouml! 203E:OverBar,oline 23DE:OverBrace \
  23B4:OverBracket,tbrk 23DC:OverParenthesis 2202:PartialD,part 41F:Pcy 1D513:Pfr 3A6:Phi 3A0:Pi \
  B1:PlusMinus,plusmn!,pm 2119:Popf,primes 2ABB:Pr 227A:Precedes,pr,prec \
  2AAF:PrecedesEqual,pre,preceq 227C:PrecedesSlantEqual,prcue,preccurlyeq \
  227E:PrecedesTilde,precsim,prsim 2033:Prime 220F:Product,prod \
  221D:Proportional,prop,propto,varpropto,vprop 1D4AB:Pscr 3A8:Psi 22:QUOT!,quot! 1D514:Qfr \
  211A:Qopf,rationals 1D4AC:Qscr 2910:RBarr,drbkarow AE:REG!,circledR,reg! 154:Racute 27EB:Rang \
  21A0:Rarr,twoheadrightarrow 2916:Rarrtl 158:Rcaron 156:Rcedil 420:Rcy \
  211C:Re,Rfr,real,realpart 220B:ReverseElement,SuchThat,ni,niv \
  21CB:ReverseEquilibrium,leftrightharpoons,lrhar 296F:ReverseUpEquilibrium,duhar 3A1:Rho \
  27E9:RightAngleBracket,rang,rangle 2192:RightArrow,ShortRightArrow,rarr,rightarrow,srarr \
  21E5:RightArrowBar,rarrb 21C4:RightArrowLeftArrow,rightleftarrows,rlarr \
  2309:RightCeiling,rceil 27E7:RightDoubleBracket,robrk 295D:RightDownTeeVector \
  21C2:RightDownVector,dharr,downharpoonright 2955:RightDownVectorBar 230B:RightFloor,rfloor \
  22A2:RightTee,vdash 21A6:RightTeeArrow,map,mapsto 295B:RightTeeVector \
  22B3:RightTriangle,vartriangleright,vrtri 29D0:RightTriangleBar \
  22B5:RightTriangleEqual,rtrie,trianglerighteq 294F:RightUpDownVector 295C:RightUpTeeVector \
  21BE:RightUpVector,uharr,upharpoonright 2954:RightUpVectorBar \
  21C0:RightVector,rharu,rightharpoonup 2953:RightVectorBar 211D:Ropf,reals 2970:RoundImplies \
  21DB:Rrightarrow,rAarr 211B:Rscr,realine 21B1:Rsh,rsh 29F4:RuleDelayed 429:SHCHcy 428:SHcy \
  42C:SOFTcy 15A:Sacute 2ABC:Sc 160:Scaron 15E:Scedil 15C:Scirc 421:Scy 1D516:Sfr \
  2191:ShortUpArrow,UpArrow,uarr,uparrow 3A3:Sigma 2218:SmallCircle,compfn 1D54A:Sopf \
  221A:Sqrt,radic 25A1:Square,squ,square 2293:SquareIntersection,sqcap \
  228F:SquareSubset,sqsub,sqsubset 2291:SquareSubsetEqual,sqsube,sqsubseteq \
  2290:SquareSuperset,sqsup,sqsupset 2292:SquareSupersetEqual,sqsupe,sqsupseteq \
  2294:SquareUnion,sqcup 1D4AE:Sscr 22C6:Star,sstarf 22D0:Sub,Subset \
  2286:SubsetEqual,sube,subseteq 227B:Succeeds,sc,succ 2AB0:SucceedsEqual,sce,succeq \
  227D:SucceedsSlantEqual,sccue,succcurlyeq 227F:SucceedsTilde,scsim,succsim 2211:Sum,sum \
  22D1:Sup,Supset 2283:Superset,sup,supset 2287:SupersetEqual,supe,supseteq DE:THORN! \
  2122:TRADE,trade 40B:TSHcy 426:TScy 9:Tab 3A4:Tau 164:Tcaron 162:Tcedil 422:Tcy 1D517:Tfr \
  2234:Therefore,there4,therefore 398:Theta 205F+200A:ThickSpace 2009:ThinSpace,thinsp \
  223C:Tilde,sim,thicksim,thksim 2243:TildeEqual,sime,simeq 2245:TildeFullEqual,cong \
  2248:TildeTilde,ap,approx,asymp,thickapprox,thkap 1D54B:Topf 20DB:TripleDot,tdot 1D4AF:Tscr \
  166:Tstrok DA:Uacute! 219F:Uarr 2949:Uarrocir 40E:Ubrcy 16C:Ubreve DB:Ucirc! 423:Ucy \
  170:Udblac 1D518:Ufr D9:Ugrave! 16A:Umacr 5F:UnderBar,lowbar 23DF:UnderBrace \
  23B5:UnderBracket,bbrk 23DD:UnderParenthesis 22C3:Union,bigcup,xcup 228E:UnionPlus,uplus \
  172:Uogon 1D54C:Uopf 2912:UpArrowBar 21C5:UpArrowDownArrow,udarr \
  2195:UpDownArrow,updownarrow,varr 296E:UpEquilibrium,udhar 22A5:UpTee,bot,bottom,perp \
  21A5:UpTeeArrow,mapstoup 2196:UpperLeftArrow,nwarr,nwarrow 2197:UpperRightArrow,nearr,nearrow \
  3D2:Upsi,upsih 3A5:Upsilon 16E:Uring 1D4B0:Uscr 168:Utilde DC:Uuml! 22AB:VDash 2AEB:Vbar \
  412:Vcy 22A9:Vdash 2AE6:Vdashl 22C1:Vee,bigvee,xvee 2016:Verbar,Vert \
  2223:VerticalBar,mid,shortmid,smid 7C:VerticalLine,verbar,vert 2758:VerticalSeparator \
  2240:VerticalTilde,wr,wreath 200A:VeryThinSpace,hairsp 1D519:Vfr 1D54D:Vopf 1D4B1:Vscr \
  22AA:Vvdash 174:Wcirc 22C0:Wedge,bigwedge,xwedge 1D51A:Wfr 1D54E:Wopf 1D4B2:Wscr 1D51B:Xfr \
  39E:Xi 1D54F:Xopf 1D4B3:Xscr 42F:YAcy 407:YIcy 42E:YUcy DD:Yacute! 176:Ycirc 42B:Ycy 1D51C:Yfr \
  1D550:Yopf 1D4B4:Yscr 178:Yuml 416:ZHcy 179:Zacute 17D:Zcaron 417:Zcy 17B:Zdot 396:Zeta \
  2128:Zfr,zeetrf 2124:Zopf,integers 1D4B5:Zscr E1:aacute! 103:abreve 223E:ac,mstpos \
  223E+333:acE 223F:acd E2:acirc! 430:acy E6:aelig! 1D51E:afr E0:agrave! 2135:alefsym,aleph \
  3B1:alpha 101:amacr 2A3F:amalg 2227:and,wedge 2A55:andand 2A5C:andd 2A58:andslope 2A5A:andv \
  2220:ang,angle 29A4:ange 2221:angmsd,measuredangle 29A8:angmsdaa 29A9:angmsdab 29AA:angmsdac \
  29AB:angmsdad 29AC:angmsdae 29AD:angmsdaf 29AE:angmsdag 29AF:angmsdah 221F:angrt 22BE:angrtvb \
  299D:angrtvbd 2222:angsph 237C:angzarr 105:aogon 1D552:aopf 2A70:apE 2A6F:apacir \
  224A:ape,approxeq 224B:apid 27:apos E5:aring! 1D4B6:ascr 2A:ast,midast E3:atilde! E4:auml! \
  2A11:awint 2AED:bNot 224C:backcong,bcong 3F6:backepsilon,bepsi 2035:backprime,bprime \
  223D:backsim,bsim 22CD:backsimeq,bsime 22BD:barvee 2305:barwed,barwedge 23B6:bbrktbrk 431:bcy \
  201E:bdquo,ldquor 29B0:bemptyv 3B2:beta 2136:beth 226C:between,twixt 1D51F:bfr \
  25EF:bigcirc,xcirc 2A00:bigodot,xodot 2A01:bigoplus,xoplus 2A02:bigotimes,xotime \
  2A06:bigsqcup,xsqcup 2605:bigstar,starf 25BD:bigtriangledown,xdtri 25B3:bigtriangleup,xutri \
  2A04:biguplus,xuplus 290D:bkarow,rbarr 29EB:blacklozenge,lozf 25B4:blacktriangle,utrif \
  25BE:blacktriangledown,dtrif 25C2:blacktriangleleft,ltrif 25B8:blacktriangleright,rtrif \
  2423:blank 2592:blk12 2591:blk14 2593:blk34 2588:block 3D+20E5:bne 2261+20E5:bnequiv 2310:bnot \
  1D553:bopf 22C8:bowtie 2557:boxDL 2554:boxDR 2556:boxDl 2553:boxDr 2550:boxH 2566:boxHD \
  2569:boxHU 2564:boxHd 2567:boxHu 255D:boxUL 255A:boxUR 255C:boxUl 2559:boxUr 2551:boxV \
  256C:boxVH 2563:boxVL 2560:boxVR 256B:boxVh 2562:boxVl 255F:boxVr 29C9:boxbox 2555:boxdL \
  2552:boxdR 2510:boxdl 250C:boxdr 2565:boxhD 2568:boxhU 252C:boxhd 2534:boxhu \
  229F:boxminus,minusb 229E:boxplus,plusb 22A0:boxtimes,timesb 255B:boxuL 2558:boxuR 2518:boxul \
  2514:boxur 2502:boxv 256A:boxvH 2561:boxvL 255E:boxvR 253C:boxvh 2524:boxvl 251C:boxvr \
  A6:brvbar! 1D4B7:bscr 204F:bsemi 5C:bsol 29C5:bsolb 27C8:bsolhsub 2022:bull,bullet 2AAE:bumpE \
  107:cacute 2229:cap 2A44:capand 2A49:capbrcup 2A4B:capcap 2A47:capcup 2A40:capdot \
  2229+FE00:caps 2041:caret 2A4D:ccaps 10D:ccaron E7:ccedil! 109:ccirc 2A4C:ccups 2A50:ccupssm \
  10B:cdot 29B2:cemptyv A2:cent! 1D520:cfr 447:chcy 2713:check,checkmark 3C7:chi 25CB:cir \
  29C3:cirE 2C6:circ 2257:circeq,cire 21BA:circlearrowleft,olarr 21BB:circlearrowright,orarr \
  24C8:circledS,oS 229B:circledast,oast 229A:circledcirc,ocir 229D:circleddash,odash \
  2A10:cirfnint 2AEF:cirmid 29C2:cirscir 2663:clubs,clubsuit 3A:colon 2C:comma 40:commat \
  2201:comp,complement 2A6D:congdot 1D554:copf 2117:copysr 21B5:crarr 2717:cross 1D4B8:cscr \
  2ACF:csub 2AD1:csube 2AD0:csup 2AD2:csupe 22EF:ctdot 2938:cudarrl 2935:cudarrr \
  22DE:cuepr,curlyeqprec 22DF:cuesc,curlyeqsucc 21B6:cularr,curvearrowleft 293D:cularrp 222A:cup \
  2A48:cupbrcap 2A46:cupcap 2A4A:cupcup 228D:cupdot 2A45:cupor 222A+FE00:cups \
  21B7:curarr,curvearrowright 293C:curarrm 22CE:curlyvee,cuvee 22CF:curlywedge,cuwed A4:curren! \
  2231:cwint 232D:cylcty 2965:dHar 2020:dagger 2138:daleth 2010:dash,hyphen 290F:dbkarow,rBarr \
  10F:dcaron 434:dcy 21CA:ddarr,downdownarrows 2A77:ddotseq,eDDot B0:deg! 3B4:delta 29B1:demptyv \
  297F:dfisht 1D521:dfr 2666:diamondsuit,diams 3DD:digamma,gammad 22F2:disin F7:div,divide! \
  22C7:divideontimes,divonx 452:djcy 231E:dlcorn,llcorner 230D:dlcrop 24:dollar 1D555:dopf \
  2251:doteqdot,eDot 2238:dotminus,minusd 2214:dotplus,plusdo 22A1:dotsquare,sdotb \
  231F:drcorn,lrcorner 230C:drcrop 1D4B9:dscr 455:dscy 29F6:dsol 111:dstrok 22F1:dtdot \
  25BF:dtri,triangledown 29A6:dwangle 45F:dzcy 27FF:dzigrarr E9:eacute! 2A6E:easter 11B:ecaron \
  2256:ecir,eqcirc EA:ecirc! 2255:ecolon,eqcolon 44D:ecy 117:edot 2252:efDot,fallingdotseq \
  1D522:efr 2A9A:eg E8:egrave! 2A96:egs,eqslantgtr 2A98:egsdot 2A99:el 23E7:elinters 2113:ell \
  2A95:els,eqslantless 2A97:elsdot 113:emacr 2205:empty,emptyset,emptyv,varnothing 2004:emsp13 \
  2005:emsp14 2003:emsp 14B:eng 2002:ensp 119:eogon 1D556:eopf 22D5:epar 29E3:eparsl 2A71:eplus \
  3B5:epsi,epsilon 3F5:epsiv,straightepsilon,varepsilon 3D:equals 225F:equest,questeq \
  2A78:equivDD 29E5:eqvparsl 2253:erDot,risingdotseq 2971:erarr 212F:escr 3B7:eta F0:eth! \
  EB:euml! 20AC:euro 21:excl 444:fcy 2640:female FB03:ffilig FB00:fflig FB04:ffllig 1D523:ffr \
  FB01:filig 66+6A:fjlig 266D:flat FB02:fllig 25B1:fltns 192:fnof 1D557:fopf 22D4:fork,pitchfork \
  2AD9:forkv 2A0D:fpartint BD:frac12!,half 2153:frac13 BC:frac14! 2155:frac15 2159:frac16 \
  215B:frac18 2154:frac23 2156:frac25 BE:frac34! 2157:frac35 215C:frac38 2158:frac45 215A:frac56 \
  215D:frac58 215E:frac78 2044:frasl 2322:frown,sfrown 1D4BB:fscr 2A8C:gEl,gtreqqless 1F5:gacute \
  3B3:gamma 2A86:gap,gtrapprox 11F:gbreve 11D:gcirc 433:gcy 121:gdot 2AA9:gescc 2A80:gesdot \
  2A82:gesdoto 2A84:gesdotol 22DB+FE00:gesl 2A94:gesles 1D524:gfr 2137:gimel 453:gjcy 2A92:glE \
  2AA5:gla 2AA4:glj 2269:gnE,gneqq 2A8A:gnap,gnapprox 2A88:gne,gneq 22E7:gnsim 1D558:gopf \
  210A:gscr 2A8E:gsime 2A90:gsiml 2AA7:gtcc 2A7A:gtcir 22D7:gtdot,gtrdot 2995:gtlPar \
  2A7C:gtquest 2978:gtrarr 2269+FE00:gvertneqq,gvnE 44A:hardcy 2948:harrcir \
  21AD:harrw,leftrightsquigarrow 210F:hbar,hslash,planck,plankv 125:hcirc 2665:hearts,heartsuit \
  2026:hellip,mldr 22B9:hercon 1D525:hfr 2925:hksearow,searhk 2926:hkswarow,swarhk 21FF:hoarr \
  223B:homtht 21A9:hookleftarrow,larrhk 21AA:hookrightarrow,rarrhk 1D559:hopf 2015:horbar \
  1D4BD:hscr 127:hstrok 2043:hybull ED:iacute! EE:icirc! 438:icy 435:iecy A1:iexcl! 1D526:ifr \
  EC:igrave! 2A0C:iiiint,qint 222D:iiint,tint 29DC:iinfin 2129:iiota 133:ijlig 12B:imacr \
  131:imath,inodot 22B7:imof 1B5:imped 2105:incare 221E:infin 29DD:infintie 22BA:intcal,intercal \
  2A17:intlarhk 2A3C:intprod,iprod 451:iocy 12F:iogon 1D55A:iopf 3B9:iota BF:iquest! 1D4BE:iscr \
  22F9:isinE 22F5:isindot 22F4:isins 22F3:isinsv 129:itilde 456:iukcy EF:iuml! 135:jcirc 439:jcy \
  1D527:jfr 237:jmath 1D55B:jopf 1D4BF:jscr 458:jsercy 454:jukcy 3BA:kappa 3F0:kappav,varkappa \
  137:kcedil 43A:kcy 1D528:kfr 138:kgreen 445:khcy 45C:kjcy 1D55C:kopf 1D4C0:kscr 291B:lAtail \
  290E:lBarr 2A8B:lEg,lesseqqgtr 2962:lHar 13A:lacute 29B4:laemptyv 3BB:lambda 2991:langd \
  2A85:lap,lessapprox AB:laquo! 291F:larrbfs 291D:larrfs 21AB:larrlp,looparrowleft 2939:larrpl \
  2973:larrsim 21A2:larrtl,leftarrowtail 2AAB:lat 2919:latail 2AAD:late 2AAD+FE00:lates \
  290C:lbarr 2772:lbbrk 7B:lbrace,lcub 5B:lbrack,lsqb 298B:lbrke 298F:lbrksld 298D:lbrkslu \
  13E:lcaron 13C:lcedil 43B:lcy 2936:ldca 2967:ldrdhar 294B:ldrushar 21B2:ldsh 2264:le,leq \
  21C7:leftleftarrows,llarr 22CB:leftthreetimes,lthree 2AA8:lescc 2A7F:lesdot 2A81:lesdoto \
  2A83:lesdotor 22DA+FE00:lesg 2A93:lesges 22D6:lessdot,ltdot 297C:lfisht 1D529:lfr 2A91:lgE \
  296A:lharul 2584:lhblk 459:ljcy 296B:llhard 25FA:lltri 140:lmidot 23B0:lmoust,lmoustache \
  2268:lnE,lneqq 2A89:lnap,lnapprox 2A87:lne,lneq 22E6:lnsim 27EC:loang 21FD:loarr \
  27FC:longmapsto,xmap 21AC:looparrowright,rarrlp 2985:lopar 1D55D:lopf 2A2D:loplus 2A34:lotimes \
  2217:lowast 25CA:loz,lozenge 28:lpar 2993:lparlt 296D:lrhard 200E:lrm 22BF:lrtri 2039:lsaquo \
  1D4C1:lscr 2A8D:lsime 2A8F:lsimg 201A:lsquor,sbquo 142:lstrok 2AA6:ltcc 2A79:ltcir 22C9:ltimes \
  2976:ltlarr 2A7B:ltquest 2996:ltrPar 25C3:ltri,triangleleft 294A:lurdshar 2966:luruhar \
  2268+FE00:lvertneqq,lvnE 223A:mDDot AF:macr!,strns 2642:male 2720:malt,maltese 25AE:marker \
  2A29:mcomma 43C:mcy 2014:mdash 1D52A:mfr 2127:mho B5:micro! 2AF0:midcir 2212:minus \
  2A2A:minusdu 2ADB:mlcp 22A7:models 1D55E:mopf 1D4C2:mscr 3BC:mu 22B8:multimap,mumap \
  22D9+338:nGg 226B+20D2:nGt 21CD:nLeftarrow,nlArr 21CE:nLeftrightarrow,nhArr 22D8+338:nLl \
  226A+20D2:nLt 21CF:nRightarrow,nrArr 22AF:nVDash 22AE:nVdash 144:nacute 2220+20D2:nang \
  2A70+338:napE 224B+338:napid 149:napos 266E:natur,natural 2A43:ncap 148:ncaron 146:ncedil \
  2A6D+338:ncongdot 2A42:ncup 43D:ncy 2013:ndash 21D7:neArr 2924:nearhk 2250+338:nedot \
  2928:nesear,toea 1D52B:nfr 21AE:nharr,nleftrightarrow 2AF2:nhpar 22FC:nis 22FA:nisd 45A:njcy \
  2266+338:nlE,nleqq 219A:nlarr,nleftarrow 2025:nldr 1D55F:nopf AC:not! 22F9+338:notinE \
  22F5+338:notindot 22F7:notinvb 22F6:notinvc 22FE:notnivb 22FD:notnivc 2AFD+20E5:nparsl \
  2202+338:npart 2A14:npolint 219B:nrarr,nrightarrow 2933+338:nrarrc 219D+338:nrarrw 1D4C3:nscr \
  2284:nsub 2AC5+338:nsubE,nsubseteqq 2285:nsup 2AC6+338:nsupE,nsupseteqq F1:ntilde! 3BD:nu \
  23:num 2116:numero 2007:numsp 22AD:nvDash 2904:nvHarr 224D+20D2:nvap 22AC:nvdash \
  2265+20D2:nvge 3E+20D2:nvgt 29DE:nvinfin 2902:nvlArr 2264+20D2:nvle 3C+20D2:nvlt \
  22B4+20D2:nvltrie 2903:nvrArr 22B5+20D2:nvrtrie 223C+20D2:nvsim 21D6:nwArr 2923:nwarhk \
  2927:nwnear F3:oacute! F4:ocirc! 43E:ocy 151:odblac 2A38:odiv 29BC:odsold 153:oelig 29BF:ofcir \
  1D52C:ofr 2DB:ogon F2:ograve! 29C1:ogt 29B5:ohbar 29BE:olcir 29BB:olcross 29C0:olt 14D:omacr \
  3C9:omega 3BF:omicron 29B6:omid 1D560:oopf 29B7:opar 29B9:operp 2228:or,vee 2A5D:ord \
  2134:order,orderof,oscr AA:ordf! BA:ordm! 22B6:origof 2A56:oror 2A57:orslope 2A5B:orv \
  F8:oslash! 2298:osol F5:otilde! 2A36:otimesas F6:ouml! 233D:ovbar B6:para! 2AF3:parsim \
  2AFD:parsl 43F:pcy 25:percnt 2E:period 2030:permil 2031:pertenk 1D52D:pfr 3C6:phi \
  3D5:phiv,straightphi,varphi 260E:phone 3C0:pi 3D6:piv,varpi 210E:planckh 2B:plus 2A23:plusacir \
  2A22:pluscir 2A25:plusdu 2A72:pluse 2A26:plussim 2A27:plustwo 2A15:pointint 1D561:popf \
  A3:pound! 2AB3:prE 2AB7:prap,precapprox 2AB9:precnapprox,prnap 2AB5:precneqq,prnE \
  22E8:precnsim,prnsim 2032:prime 232E:profalar 2312:profline 2313:profsurf 22B0:prurel \
  1D4C5:pscr 3C8:psi 2008:puncsp 1D52E:qfr 1D562:qopf 2057:qprime 1D4C6:qscr 2A16:quatint \
  3F:quest 291C:rAtail 2964:rHar 223D+331:race 155:racute 29B3:raemptyv 2992:rangd 29A5:range \
  BB:raquo! 2975:rarrap 2920:rarrbfs 2933:rarrc 291E:rarrfs 2945:rarrpl 2974:rarrsim \
  21A3:rarrtl,rightarrowtail 219D:rarrw,rightsquigarrow 291A:ratail 2236:ratio 2773:rbbrk \
  7D:rbrace,rcub 5D:rbrack,rsqb 298C:rbrke 298E:rbrksld 2990:rbrkslu 159:rcaron 157:rcedil \
  440:rcy 2937:rdca 2969:rdldhar 21B3:rdsh 25AD:rect 297D:rfisht 1D52F:rfr 296C:rharul 3C1:rho \
  3F1:rhov,varrho 21C9:rightrightarrows,rrarr 22CC:rightthreetimes,rthree 2DA:ring 200F:rlm \
  23B1:rmoust,rmoustache 2AEE:rnmid 27ED:roang 21FE:roarr 2986:ropar 1D563:ropf 2A2E:roplus \
  2A35:rotimes 29:rpar 2994:rpargt 2A12:rppolint 203A:rsaquo 1D4C7:rscr 22CA:rtimes \
  25B9:rtri,triangleright 29CE:rtriltri 2968:ruluhar 211E:rx 15B:sacute 2AB4:scE \
  2AB8:scap,succapprox 161:scaron 15F:scedil 15D:scirc 2AB6:scnE,succneqq 2ABA:scnap,succnapprox \
  22E9:scnsim,succnsim 2A13:scpolint 441:scy 22C5:sdot 2A66:sdote 21D8:seArr A7:sect! 3B:semi \
  2929:seswar,tosa 2736:sext 1D530:sfr 266F:sharp 449:shchcy 448:shcy AD:shy! 3C3:sigma \
  3C2:sigmaf,sigmav,varsigma 2A6A:simdot 2A9E:simg 2AA0:simgE 2A9D:siml 2A9F:simlE 2246:simne \
  2A24:simplus 2972:simrarr 2A33:smashp 29E4:smeparsl 2323:smile,ssmile 2AAA:smt 2AAC:smte \
  2AAC+FE00:smtes 44C:softcy 2F:sol 29C4:solb 233F:solbar 1D564:sopf 2660:spades,spadesuit \
  2293+FE00:sqcaps 2294+FE00:sqcups 1D4C8:sscr 2606:star 2282:sub,subset 2AC5:subE,subseteqq \
  2ABD:subdot 2AC3:subedot 2AC1:submult 2ACB:subnE,subsetneqq 228A:subne,subsetneq 2ABF:subplus \
  2979:subrarr 2AC7:subsim 2AD5:subsub 2AD3:subsup 266A:sung B9:sup1! B2:sup2! B3:sup3! \
  2AC6:supE,supseteqq 2ABE:supdot 2AD8:supdsub 2AC4:supedot 27C9:suphsol 2AD7:suphsub \
  297B:suplarr 2AC2:supmult 2ACC:supnE,supsetneqq 228B:supne,supsetneq 2AC0:supplus 2AC8:supsim \
  2AD4:supsub 2AD6:supsup 21D9:swArr 292A:swnwar DF:szlig! 2316:target 3C4:tau 165:tcaron \
  163:tcedil 442:tcy 2315:telrec 1D531:tfr 3B8:theta 3D1:thetasym,thetav,vartheta FE:thorn! \
  D7:times! 2A31:timesbar 2A30:timesd 2336:topbot 2AF1:topcir 1D565:topf 2ADA:topfork \
  2034:tprime 25B5:triangle,utri 225C:triangleq,trie 25EC:tridot 2A3A:triminus 2A39:triplus \
  29CD:trisb 2A3B:tritime 23E2:trpezium 1D4C9:tscr 446:tscy 45B:tshcy 167:tstrok 2963:uHar \
  FA:uacute! 45E:ubrcy 16D:ubreve FB:ucirc! 443:ucy 171:udblac 297E:ufisht 1D532:ufr F9:ugrave! \
  2580:uhblk 231C:ulcorn,ulcorner 230F:ulcrop 25F8:ultri 16B:umacr 173:uogon 1D566:uopf \
  3C5:upsi,upsilon 21C8:upuparrows,uuarr 231D:urcorn,urcorner 230E:urcrop 16F:uring 25F9:urtri \
  1D4CA:uscr 22F0:utdot 169:utilde FC:uuml! 29A7:uwangle 2AE8:vBar 2AE9:vBarv 299C:vangrt \
  228A+FE00:varsubsetneq,vsubne 2ACB+FE00:varsubsetneqq,vsubnE 228B+FE00:varsupsetneq,vsupne \
  2ACC+FE00:varsupsetneqq,vsupnE 432:vcy 22BB:veebar 225A:veeeq 22EE:vellip 1D533:vfr 1D567:vopf \
  1D4CB:vscr 299A:vzigzag 175:wcirc 2A5F:wedbar 2259:wedgeq 2118:weierp,wp 1D534:wfr 1D568:wopf \
  1D4CC:wscr 1D535:xfr 3BE:xi 22FB:xnis 1D569:xopf 1D4CD:xscr FD:yacute! 44F:yacy 177:ycirc \
  44B:ycy A5:yen! 1D536:yfr 457:yicy 1D56A:yopf 1D4CE:yscr 44E:yucy FF:yuml! 17A:zacute \
  17E:zcaron 437:zcy 17C:zdot 3B6:zeta 1D537:zfr 436:zhcy 21DD:zigrarr 1D56B:zopf 1D4CF:zscr \
  200D:zwj 200C:zwnj
  """
