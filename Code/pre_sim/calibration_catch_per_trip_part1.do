/*******************************************************************************
 Script:       calibration_catch_per_trip_part1.do
 Status:       Refactored September 2026 to remove copy-paste duplication.
               Validated before it replaced the original: with both versions
               run from the same RNG state, every output file matched exactly
               (cf + datasignature, or byte-for-byte for CSV) at $ndraws = 101.
               The pre-refactor original is in git history:
                 git show fc318d1:Code/pre_sim/<this file name>
 Purpose:      Uses MRIP trip and catch records to build the calibration-year
               catch-per-trip inputs for the copula simulation, plus the MRIP
               benchmark totals used later to check the simulation.
               Part A: estimates survey-weighted mean harvest-, discard-, and
                 catch-per-trip and their standard errors by month/mode/area/
                 species-domain (the "my_dom_id_string" strata). Strata with a
                 single PSU have no SE. These are imputed from neighboring-month
                 strata (an approach loosely modeled on MRIP hot/cold-deck
                 imputation). Flags strata where keep and release never co-occur
                 (or are perfectly correlated) so the copula treats them as
                 independent. Saves baseline_mrip_catch_processed.dta for the R
                 copula step.
               Part B: computes survey-weighted MRIP catch TOTALS by mode, by
                 mode-month, and by mode-season, as benchmarks the simulated
                 calibration-year totals are later compared against.
 Inputs:       $triplist, $catchlist (tidied MRIP extracts),
               $misc_data_cd/MRIP_COD_ALL_SITE_LIST.csv (site -> stock-area map).
 Outputs:      $misc_data_cd/baseline_mrip_catch_processed.{xlsx,dta},
               $misc_data_cd/mrip_catch_by_mode.dta,
               $misc_data_cd/mrip_catch_by_mode_month.dta,
               $misc_data_cd/mrip_catch_by_mode_season.dta.
 Dependencies: Globals $seed, $calibration_year, $triplist, $catchlist,
               $misc_data_cd (set in model_wrapper.do). User commands
               dsconcat, renvarlab.
 Pipeline:     Step 5a. Gated by `catch_per_trip1' in model_wrapper.do. Its
               output feeds copula_modeling_calibration.R (step 5b), then
               calibration_catch_per_trip_part2.do (step 5c).

 What changed relative to the original (line numbers below refer to the
 pre-refactor file at git commit fc318d1):
   The original repeated one ~158-line MRIP prep block four times (Part A,
   B.1, B.2, B.3), a svy/postfile estimation loop four times, a results
   decoder four times, and an export block three times. Each of those is now
   a program defined once at the top of this file:
     prep_mrip_trip_catch   original lines 53-210 / 506-663 / 733-889 / 956-1116
     post_svy_by_domain     original lines 232-257 / 666-691 / 892-917 / 1119-1144
     decode_svy_domains     original lines 262-271 / 696-705 / 922-931 / 1149-1158
     split_domain_string    original lines 281-285 / 367-371 and inside export
     export_mrip_totals     original lines 706-722 / 932-948 / 1159-1179
   The cod/hadd pairs in Part A (original 395-403, 416-426, 431-473) are
   now foreach loops over the species prefix. The SE-imputation loop
   (original 300-357) is unchanged apart from delimiting.
   Known oddities in the original are preserved on purpose, because this
   file must match the original exactly. They are marked "PRESERVED" below.
*******************************************************************************/

#delimit ;

/******************************************************************************/
/******************************************************************************/
/* Programs (defined once, used by Part A and by each Part B sub-block)       */
/******************************************************************************/
/******************************************************************************/

/******************************************************************************
 make_domain_expr
 Builds the Stata string expression that joins a list of variables with "_",
 e.g. vars(area_s month mode1 common_dom) returns
   r(expr) = area_s+"_"+month+"_"+mode1+"_"+common_dom
 which is exactly the expression text the original file used, so the values
 produced are identical.
 Parameters:
   vars : whitespace-separated list of string variables, in the order joined
******************************************************************************/
capture program drop make_domain_expr ;
program define make_domain_expr, rclass ;
    syntax , VARS(string) ;
    local expr "" ;
    local k = 0 ;
    foreach v of local vars {;
        local k = `k' + 1 ;
        if `k' == 1 {;
            local expr `"`v'"' ;
        };
        else {;
            local expr `"`expr'+"_"+`v'"' ;
        };
    };
    return local expr `"`expr'"' ;
end ;

/******************************************************************************
 prep_mrip_trip_catch
 Reads the tidied MRIP trip and catch extracts, merges catch onto trips,
 restricts to ME/NH/MA and the calibration year, classifies mode, species
 domain (ATLCO vs ZZ) and stock area (WGOM vs XX), builds per-trip cod and
 haddock keep/release/catch totals, collapses to one row per trip, svysets,
 and saves two caller-owned tempfiles. This is the block the original
 repeated four times.
 Parameters:
   domvars      : variables joined with "_" to form the INITIAL
                  my_dom_id_string. This string is the secondary sort key when
                  collapsing to one row per trip, so it must be passed exactly
                  as the original block built it.
   basefile     : path of a tempfile created by the caller. Receives the
                  trip-level, svyset data.
   domainsfile  : path of a tempfile created by the caller. Receives the
                  my_dom_id <-> my_dom_id_string map.
   finaldomvars : optional. If given, my_dom_id_string is REPLACED with these
                  variables joined by "_" after the collapse. Part A and B.1 do
                  this, B.2 and B.3 do not.
   season       : optional flag. If given, a winter/summer season variable is
                  generated from month before the domain string is built.
                  Used by B.3 only.
 Deviations from the original, all output-identical:
   D-a  the site-list merge always uses nogen. The original omitted nogen in
        B.1-B.3, leaving a _merge column in a basefile that B never reads.
   D-b  tostring wave/year always runs before the domain string is built
        (Part A's order). B.2/B.3 had it after. Affects in-memory variable
        order only, and no Part B output depends on that order.
******************************************************************************/
capture program drop prep_mrip_trip_catch ;
program define prep_mrip_trip_catch ;
    syntax , DOMVARS(string) BASEFILE(string) DOMAINSFILE(string)
             [ FINALDOMVARS(string) SEASON ] ;

    /* Pull in MRIP data */
    clear ;
    mata: mata clear ;

    tempfile tl1 cl1 ;
    dsconcat $triplist ;

    sort year strat_id psu_id id_code ;
    drop if strmatch(id_code, "*xx*")==1 ;
    duplicates drop ;
    save `tl1' ;
    clear ;

    dsconcat $catchlist ;
    sort year strat_id psu_id id_code ;
    replace common=subinstr(lower(common)," ","",.) ;
    save `cl1' ;
	

    use `tl1' ;
    /* Keep all trips including catch==0 */
    merge 1:m year strat_id psu_id id_code using `cl1', keep(1 3) nogenerate ;
    replace var_id=strat_id if strmatch(var_id,"") ;

    /* Format MRIP data for estimation */
    gen state="MA" if st==25 ;
    replace state="MD" if st==24 ;
    replace state="RI" if st==44 ;
    replace state="CT" if st==9 ;
    replace state="NY" if st==36 ;
    replace state="NJ" if st==34 ;
    replace state="DE" if st==10 ;
    replace state="VA" if st==51 ;
    replace state="NC" if st==37 ;
    replace state="ME" if st==23 ;
    replace state="NH" if st==33 ;

    /* Ensure only relevant states and year */
    keep if inlist(st, 23, 33, 25) ;
    keep if $calibration_year ;
	tab state year ;
    gen st2 = string(st,"%02.0f") ;

    gen mode1="sh" if inlist(mode_fx, "1", "2", "3") ;
    replace mode1="pr" if inlist(mode_fx, "7") ;
    replace mode1="fh" if inlist(mode_fx, "4", "5") ;

    /* drop shore trips */
    drop if mode1=="sh" ;

    /* classify trips into the domain we care about (caught or targeted cod
       or haddock) and everything else, marked "ZZ". */
    replace prim1_common=subinstr(lower(prim1_common)," ","",.) ;
    replace prim2_common=subinstr(lower(prim2_common)," ","",.) ;

    /* We need to retain 1 observation for each strat_id, psu_id, and id_code
       A.  Trip targeted or caught cod or haddock -> domain "ATLCO"
       B.  Trip did not target or catch either species -> domain "ZZ" */
    gen common_dom="ZZ" ;
    replace common_dom="ATLCO" if inlist(common, "atlanticcod") ;
    replace common_dom="ATLCO" if inlist(common, "haddock") ;

    replace common_dom="ATLCO"  if inlist(prim1_common, "atlanticcod") ;
    replace common_dom="ATLCO"  if inlist(prim1_common, "haddock") ;

    /* MRIP-Western GoM site allocations */
    preserve ;
    import delimited using "$misc_data_cd/MRIP_COD_ALL_SITE_LIST.csv", clear ;
    keep if inlist(state, "MA", "ME") ;
    keep state intsite nmfs_stock_area nmfs_stat_area ;
    sort intsite nmfs_stock_area ;
    replace nmfs_stock_area="WGOM" if inlist(nmfs_stat_area, 521, 526, 541, 514, 513, 515) ;
    replace nmfs_stock_area="XX" if !inlist(nmfs_stat_area, 521, 526, 541, 514, 513, 515) ;
    keep nmfs_stock_area intsite nmfs_stat_area state ;
    duplicates drop ;
    tempfile mrip_sites ;
    save `mrip_sites', replace ;
    restore ;

    /* D-a: nogen in every instance (see header of this program) */
    merge m:1 intsite state using `mrip_sites',  keep(1 3) nogen ;

    /* classify into WGOM or not WGOM. All NH sites are classified as WGOM. */
    gen str3 area_s="XX" ;
    replace area_s="WGOM" if st2=="33" ;
    replace area_s=nmfs_stock_area if inlist(st2, "25", "23") ;

    /* D-b: tostring before the domain string in every instance */
    tostring wave, gen(wv2) ;
    tostring year, gen(yr2) ;

    if "`season'" != "" {;
        gen season= "winter" if inlist(month, "09", "10", "11", "12", "01", "02", "03", "04") ;
        replace season="summer" if inlist(month, "05", "06", "07", "08") ;
    };

    make_domain_expr, vars(`domvars') ;
    gen my_dom_id_string=`r(expr)' ;

    /* Define the list of species to process and loop over each species */
    local species "atlanticcod haddock" ;
    foreach s of local species {;

        /* Create short species prefix (cod, hadd) */
        local short = substr("`s'", 1, 4) ;
        if "`s'" == "atlanticcod" local short "cod" ;
        if "`s'" == "haddock"     local short "hadd" ;

        /* Generate species-specific totals */
        gen `short'_tot_cat = tot_cat if common == "`s'" ;
        egen sum_`short'_tot_cat = sum(`short'_tot_cat), by(strat_id psu_id id_code) ;

        gen `short'_harvest = landing if common == "`s'" ;
        egen sum_`short'_harvest = sum(`short'_harvest), by(strat_id psu_id id_code) ;

        gen `short'_releases = release if common == "`s'" ;
        egen sum_`short'_releases = sum(`short'_releases), by(strat_id psu_id id_code) ;
    };

    rename sum_cod_tot_cat cod_cat ;
    rename sum_cod_harvest cod_keep ;
    rename sum_cod_releases cod_rel ;
    rename sum_hadd_tot_cat hadd_cat ;
    rename sum_hadd_harvest hadd_keep ;
    rename sum_hadd_releases hadd_rel ;

    /* Set a variable "no_dup"=0 if the record is a cod or haddock catch record
       and no_dup=1 otherwise */
    gen no_dup=0 ;
    replace no_dup=1 if  strmatch(common, "atlanticcod")==0 ;
    replace no_dup=1 if strmatch(common, "haddock")==0 ;

    /* We sort on year, strat_id, psu_id, id_code, "no_dup", and
       "my_dom_id_string". For records with duplicate year, strat_id, psu_id,
       and id_codes, the first entry will be the cod/haddock catch record if it
       exists (domain "ATLCO"). If there is no cod/haddock catch but the trip
       targeted or caught either species, the secondary sort on
       "my_dom_id_string" ensures the trip is properly classified.
       After sorting, we generate a count variable (count_obs1 from 1....n)
       and keep only the "first" observation within each "year, strat_id,
       psu_id, and id_codes" group. */
    bysort year strat_id psu_id id_code (my_dom_id_string no_dup): gen count_obs1=_n ;

    /* This keeps only one record for trips with catch of multiple species. We
       have already computed catch of the species of interest above and saved
       these in a trip-row */
    keep if count_obs1==1 ;

    order strat_id psu_id id_code no_dup my_dom_id_string count_obs1 common ;

    if "`finaldomvars'" != "" {;
        make_domain_expr, vars(`finaldomvars') ;
        replace my_dom_id_string=`r(expr)' ;
    };

    svyset psu_id [pweight= wp_int], strata(strat_id) singleunit(certainty) ;

    drop if wp_int==0 ;
    encode my_dom_id_string, gen(my_dom_id) ;

    preserve ;
    keep my_dom_id my_dom_id_string ;
    duplicates drop ;
	qui count;
	di "r(N) observations in domainsfile";
    save "`domainsfile'", replace ;
    restore ;
	qui count;
	di "r(N) observations in basefile";

    save "`basefile'", replace ;
end ;

/******************************************************************************
 post_svy_by_domain
 Runs svy: <stat> for each variable, over(my_dom_id), and collects estimate,
 SE and 95% CI for every domain into a postfile. On exit the collected
 results are the dataset in memory (varname, domain, <stat>, se, ll95, ul95).
 Requires the data to be svyset with my_dom_id present.
 Parameters:
   stat : "mean" or "total". Also names the estimate column in the results.
   vars : variables to estimate, in order.
******************************************************************************/
capture program drop post_svy_by_domain ;
program define post_svy_by_domain ;
    syntax , STAT(string) VARS(string) ;

    tempfile results ;
    postfile handle str15 varname str15 domain float `stat' se ll95 ul95 using `results', replace ;

    foreach var of local vars {;

        svy: `stat' `var', over(my_dom_id) ;

        /* Grab result matrix and domain labels */
        matrix M = r(table) ;
        local colnames : colnames M ;

        /* Loop over columns (domains) */
        foreach col of local colnames {;
            local m  = M[1, "`col'"] ;
            local se = M[2, "`col'"] ;
            local lb = M[5, "`col'"] ;
            local ub = M[6, "`col'"] ;

            post handle ("`var'") ("`col'") (`m') (`se') (`lb') (`ub') ;
        };
    };

    postclose handle ;

    /* Load results back into memory */
    use `results', clear ;
end ;

/******************************************************************************
 decode_svy_domains
 The r(table) column names posted by post_svy_by_domain look like
 c.<var>@<k>bn.my_dom_id. This extracts <k>, the encoded my_dom_id, and
 merges the domain string back on. Leaves _merge in the data, as the
 original did. The caller's next keep drops it.
 Parameters:
   domainsfile : the my_dom_id <-> my_dom_id_string map written by
                 prep_mrip_trip_catch
******************************************************************************/
capture program drop decode_svy_domains ;
program define decode_svy_domains ;
    syntax , DOMAINSFILE(string) ;

    split domain, parse("@") ;
    drop domain1 ;
    split domain2, parse(.) ;
    split domain21, parse(b) ;

    drop domain2 domain21 domain22 domain212 ;
    destring domain211, replace ;
    rename domain211 my_dom_id ;
    merge m:1 my_dom_id using "`domainsfile'" ;
    sort varname  my_dom_id ;
end ;

/******************************************************************************
 split_domain_string
 Splits my_dom_id_string on "_" and renames the pieces in order.
 Parameters:
   names : new names for the pieces, in order. The count must equal the
           number of "_"-separated parts, exactly as the original's renames
           assumed.
******************************************************************************/
capture program drop split_domain_string ;
program define split_domain_string ;
    syntax , NAMES(string) ;

    split my_dom_id_string, parse(_) ;
    local k = 0 ;
    foreach n of local names {;
        local k = `k' + 1 ;
        rename my_dom_id_string`k' `n' ;
    };
end ;

/******************************************************************************
 export_mrip_totals
 Part B tidy-and-save: reshapes the decoded svy: total results wide by
 variable, splits the domain string, keeps WGOM/ATLCO, postfixes every
 estimate column with _mrip, orders, and saves.
 Parameters:
   domvars : names of the domain-string parts, in order (e.g. mode area_s
             common_dom). Must include area_s and common_dom.
   saveas  : full path of the .dta to write
 Deviation D-c (output-identical): the original B.3 ran its two keep-if
 filters in the opposite order and ran order before renvarlab. Row filters
 commute, and order followed by rename-in-place gives the same variable
 order as rename followed by order.
******************************************************************************/
capture program drop export_mrip_totals ;
program define export_mrip_totals ;
    syntax , DOMVARS(string) SAVEAS(string) ;

    keep varname total se my_dom_id_string ll95 ul95 ;
    reshape wide total se ll95 ul95, i(my_dom_id_string) j(varname) string ;

    split_domain_string, names(`domvars') ;
    keep if area_s=="WGOM" ;
    keep if common_dom=="ATLCO" ;

    ds my_dom_id_string `domvars', not ;
    renvarlab `r(varlist)', postfix(_mrip) ;

    order my_dom_id_string `domvars' ;

    save "`saveas'", replace ;
end ;


/******************************************************************************/
/******************************************************************************/
/* Part A: Mean catch-per-trip by stratum, with SE imputation                 */
/******************************************************************************/
/******************************************************************************/

di "Part A: estimating mean catch-per-trip and standard errors by stratum" ;
set seed $seed ;

tempfile domains basefile ;
prep_mrip_trip_catch, domvars(area_s month mode1 common_dom)
                      finaldomvars(month mode1 area_s common_dom)
                      basefile("`basefile'") domainsfile("`domains'") ;

/* Here I will estimate mean catch/harvest/discards per trip for each strata
   in order to identify strata with missing SE.
   For strata with missing SE's, I'll follow similar approach to MRIP's hot
   and cold deck imputation for observations with missing lengths and weights.

   From the MRIP data handbook:
   "For intercepted angler trips with landings where both length and weight
   measurements are missing, paired length and weight observations are imputed
   from complete cases using hot and cold deck imputation. (Complete cases
   include records with both length and weight data available, as well as
   records where we were able to compute a missing length or weight using the
   length-weight modeling described above.) Up to five rounds of imputation
   are conducted in an attempt to fill in missing values. These rounds begin
   with imputation cells that correspond to the most detailed MRIP estimation
   cells, but are aggregated to higher levels in subsequent rounds to bring in
   more length-weight data.
     - Round 1: Current year, two-month sampling wave, sub-region, state, mode,
       area fished, species.
     - Round 2: Current year, half-year, sub-region, state, mode, species.
     - Round 3: Current + most recent prior year, two-month sampling wave,
       sub-region, state, mode, area fished, species.
     - Round 4: Current + most recent prior year, sub-region, state, mode,
       species.
     - Round 5: Current + most recent prior year, sub-region, species."

   The calibration estimation strata is: current year + month + mode, for
   harvest/discards/catch per trip.
   For strata with missing, I'll impute a PSE from other strata and apply it
   to the missing-SE strata.
     - Round 1: current year + current and neighboring month + state + mode */

post_svy_by_domain, stat(mean) vars(cod_keep cod_rel cod_cat hadd_keep hadd_rel hadd_cat) ;
decode_svy_domains, domainsfile("`domains'") ;
keep varname mean se my_dom_id_string ;
drop if mean==0 ;

gen pse=se/mean ;
gen missing_se=. ;

tempfile base_results ;
save `base_results', replace ;


/*parse the domain string and drop things like 08_pr_XX-ATLCO that we do not need about */
split_domain_string, names(month mode area_s common_dom) ;
qui count  ; 

display "There are `r(N)' domains in total";

if r(N) == 0 {;
    display "No observations after estimating. This might be trouble." ;
};

qui count if area_s=="WGOM" & common_dom=="ATLCO" ; 
display "There are `r(N)' WGOM ATLCO domains";

if r(N) == 0 {;
    display "No WGOM ATLCO domains. This might be trouble." ;
};

keep if area_s=="WGOM" ;
keep if common_dom=="ATLCO" ;

/*Impute if necessary */
count if se==. ; 
if r(N) == 0 {;
    display "No imputation necessary. Skipping se imputation ." ;
};
else if r(N) > 0{ ;
    display "Imputing missing standard errors for `r(N)' WGOM ATLCO domains."; 
	
keep if se==. ;
list my_dom_id_string common_dom area_s varname mean se; 


/*Neighbor months move from months of low activity to months of high activity, from both sides of the calendar year*/
gen neighbor_month=""; 
replace neighbor_month="04" if month=="03"; 
replace neighbor_month="05" if month=="04"; 
replace neighbor_month="06" if month=="05"; 
replace neighbor_month="07" if month=="06"; 

replace neighbor_month="11" if month=="12"; 
replace neighbor_month="10" if month=="11"; 
replace neighbor_month="09" if month=="10"; 
replace neighbor_month="08" if month=="09"; 

gen strata_id=_n ;
levelsof strata_id, local(stratz) ;

tempfile missing_se ;
save `missing_se', replace ;

/* Round 1 of SE imputation. Left as in the original by decision during the
   refactor: one svy: mean per missing-SE stratum, posting the
   stratum's domain string rather than the r(table) column name. */
global impute ;
quietly foreach s of local stratz {;
    u `missing_se', clear ;
    keep if strata_id==`s' ;

    levelsof mode, local(md) clean ;
    levelsof month, local(month1) clean ;
    levelsof common_dom, local(common_dom1) clean ;
    levelsof area_s, local(area_s1) clean ;
    levelsof neighbor_month, local(month2) clean ;
    levelsof varname, local(outcome) clean ;
    levelsof my_dom_id_string, local(my_dom_id_string) clean ;

    u `basefile', clear ;
	gen in_sample if mode1=="`md'" & inlist(month, "`month1'", "`month2'") & area_s=="`area_s1'" & common_dom=="`common_dom1'" ;
    drop my_dom_id_string my_dom_id ;
    gen my_dom_id_string="`my_dom_id_string'" ;
    encode my_dom_id_string, gen(my_dom_id) ;

    /* Create a postfile to collect results */
    tempfile results ;
    postfile handle2 str15 varname str15 domain float mean se ll95 ul95 using `results', replace ;

    /* Run svy mean for the variable by domain */
	svy, subpop(if in_sample): mean `outcome', over(my_dom_id) ;
    
	/* Grab result matrix and domain labels */
    matrix M = r(table) ;
    local colnames : colnames M ;

    /* Loop over columns (domains) */
    foreach col of local colnames {;
        local m  = M[1, "`col'"] ;
        local se = M[2, "`col'"] ;
        local lb = M[5, "`col'"] ;
        local ub = M[6, "`col'"] ;

        post handle2 ("`outcome'") ("`my_dom_id_string'") (`m') (`se') (`lb') (`ub') ;
    };

    postclose handle2 ;

    /* Load results back into memory */
    use `results', clear ;

    gen pse_impute=se/mean ;
    rename domain my_dom_id_string ;
    keep varname pse_impute my_dom_id_string ;

    tempfile impute`s' ;
    save `impute`s'', replace ;
    global impute "$impute "`impute`s''" " ;
	noisily display "finished imputing `s'" ;
};

dsconcat $impute ;

merge 1:1  varname my_dom_id_string using `missing_se' ;
tab _merge;
keep if _merge==3 ;
drop _merge ;
merge 1:1 varname my_dom_id_string using `base_results' ;
tab _merge;

replace se=mean*pse_impute if se==. & _merge==3 ;
drop month mode area_s common ;

replace missing_se=1 if _merge==3 ;
drop _merge ;

display "Imputation done";
 
};

/* Stop code if non-zero mean harvest/discards/catch-per-trip are missing
   standard errors */
summarize if mean != 0 & missing(se) ;
if r(N) > 0 {;
    display "Stopping: mean is not zero and se is missing for some observations." ;
    exit 1 ;
};


sort my_dom_id_string var ;
drop pse ;
keep varname my mean se missing ;
reshape wide mean se missing, i(my) j(varname) string ;

/* make indicator variables for whether each domain contains keep, discards,
   or keep and discards of each species */
mvencode meanhadd_keep meanhadd_rel  meancod_keep meancod_rel, mv(0) override ;

foreach sp in cod hadd {;
    gen `sp'_only_keep=1 if mean`sp'_keep>0 & mean`sp'_rel==0 ;
    gen `sp'_only_rel=1 if mean`sp'_rel>0 & mean`sp'_keep==0 ;
    gen `sp'_keep_and_rel=1 if mean`sp'_rel>0 & mean`sp'_keep>0 ;
    gen `sp'_no_catch=1 if mean`sp'_rel==0 & mean`sp'_keep==0 ;
};

mvencode cod_only_keep cod_only_rel cod_keep_and_rel cod_no_catch hadd_only_keep hadd_only_rel hadd_keep_and_rel hadd_no_catch, mv(0) override ;

merge 1:m my_dom_id_string using `basefile' ;

/* drop non-WGOM and non-dom catch.
   D-d: the original had this line twice in a row. The second was a no-op. */
drop if strmatch(my_dom_id_string, "*XX*")==1 | strmatch(my_dom_id_string, "*ZZ*")==1 ;

/* condition for when keep and release are both positive for a stratum, but
   they never occur on the same trip. Will model these distributions as
   independent */
foreach sp in cod hadd {;
    gen tab=1 if `sp'_keep>0 & `sp'_keep!=. & `sp'_rel>0 & `sp'_rel!=. ;
    egen sumtab=sum(tab), by(my_dom_id_string) ;
    gen `sp'_keep_and_rel_ind=1 if `sp'_keep_and_rel==1 & sumtab==0 ;
    replace `sp'_keep_and_rel=0 if `sp'_keep_and_rel_ind==1 ;
    drop tab sumtab ;
};

/* condition for when keep and release are both positive for a stratum, but
   occurred together on only one trip so that the correlation==1.
   Will model these distributions as independent */
foreach sp in cod hadd {;
    gen perfect_corr=. ;
    levelsof my_dom_id_string if `sp'_keep_and_rel==1, local(doms) ;
    foreach d of local doms {;
        di "`d'" ;
        egen rank_keep = rank(`sp'_keep) if my_dom_id_string=="`d'" ;
        egen rank_rel  = rank(`sp'_rel) if my_dom_id_string=="`d'" ;
        count if  my_dom_id_string=="`d'" ;
        if `r(N)'>1 {;
            corr rank_keep rank_rel if my_dom_id_string=="`d'"  [aw=wp_int] ;
            if `r(rho)'==1 | `r(rho)'==. {;
                replace perfect_corr=1 if my_dom_id_string=="`d'" ;
            };
        };
        drop rank* ;
    };

    replace `sp'_keep_and_rel=0 if `sp'_keep_and_rel==1 & perfect_corr==1 ;
    replace `sp'_keep_and_rel_ind=1 if perfect_corr==1 ;
    drop perfect_corr ;
};

keep wp_int my_dom_id_string meancod_cat-id_code year common_dom cod_tot_cat-hadd_rel cod_keep_and_rel_ind hadd_keep_and_rel_ind ;

mvencode se*, mv(0) override ;
mvencode missing*, mv(0) override ;
mvencode mean*, mv(0) override ;
replace cod_no_catch=1 if meancod_rel==0 & meancod_keep==0 ;
replace hadd_no_catch=1 if meanhadd_rel==0 & meanhadd_keep==0 ;

/* The .dta is saved from a re-import of the .xlsx, so its types are whatever
   survived the Excel round-trip. Preserved exactly. */
export excel "$misc_data_cd\baseline_mrip_catch_processed.xlsx", firstrow(variables) replace ;
import excel using "$misc_data_cd\baseline_mrip_catch_processed.xlsx", clear first ;

save "$misc_data_cd\baseline_mrip_catch_processed.dta", replace ;


/******************************************************************************/
/******************************************************************************/
/* Part B: Survey-weighted MRIP catch totals (benchmarks for the simulation)  */
/******************************************************************************/
/******************************************************************************/
/* Each sub-block re-reads and re-preps the raw MRIP data from scratch, as the
   original did, differing only in the domain string. The initial domvars are
   passed exactly as each original block built them, because that string is
   a sort key when collapsing to one row per trip. */

/******************************************************************************/
/* Part B.1: Totals by mode                                                   */
/******************************************************************************/
di "Part B.1: MRIP catch totals by mode" ;

tempfile domains basefile ;
prep_mrip_trip_catch, domvars(area_s month mode1 common_dom)
                      finaldomvars(mode1 area_s common_dom)
                      basefile("`basefile'") domainsfile("`domains'") ;
post_svy_by_domain, stat(total) vars(cod_keep cod_rel cod_cat hadd_keep hadd_rel hadd_cat) ;
decode_svy_domains, domainsfile("`domains'") ;
export_mrip_totals, domvars(mode area_s common_dom)
                    saveas("$misc_data_cd\mrip_catch_by_mode.dta") ;

/******************************************************************************/
/* Part B.2: Totals by mode and month                                         */
/******************************************************************************/
di "Part B.2: MRIP catch totals by mode and month" ;

tempfile domains basefile ;
prep_mrip_trip_catch, domvars(month mode1 area_s common_dom)
                      basefile("`basefile'") domainsfile("`domains'") ;
post_svy_by_domain, stat(total) vars(cod_keep cod_rel cod_cat hadd_keep hadd_rel hadd_cat) ;
decode_svy_domains, domainsfile("`domains'") ;
export_mrip_totals, domvars(month mode area_s common_dom)
                    saveas("$misc_data_cd\mrip_catch_by_mode_month.dta") ;

/******************************************************************************/
/* Part B.3: Totals by mode and season (winter = Sep-Apr, summer = May-Aug)   */
/******************************************************************************/
di "Part B.3: MRIP catch totals by mode and season" ;

tempfile domains basefile ;
prep_mrip_trip_catch, domvars(season mode1 area_s common_dom) season
                      basefile("`basefile'") domainsfile("`domains'") ;
post_svy_by_domain, stat(total) vars(cod_keep cod_rel cod_cat hadd_keep hadd_rel hadd_cat) ;
decode_svy_domains, domainsfile("`domains'") ;
export_mrip_totals, domvars(season mode area_s common_dom)
                    saveas("$misc_data_cd\mrip_catch_by_mode_season.dta") ;

#delimit cr
