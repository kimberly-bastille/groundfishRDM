 /*******************************************************************************
 Script:       model_wrapper.do
 Purpose:      Master Stata wrapper for the GroundfishRDM pre-simulation
               pipeline. Sets the year-specific global parameters (calibration
               and projection windows, federal holidays, number of draws, seed),
               configures project directories, then runs the pre-simulation
               steps in order via on/off execution-control toggles. Ends by
               launching the R simulation wrapper (R code wrapper.R).
 Inputs:       None read directly here; each sub-script reads its own inputs.

 Outputs:      None written directly; orchestrates sub-scripts that write to
               $misc_data_cd, $calib_catch_draws_cd and $figure_cd. Writes a
               timestamped SMCL log to $log_dir.
 Dependencies: Global $developer must be set BEFORE running, and the working
               directory must already be the project root so that `here'
               resolves correctly (the header comment below describes the
               profile.do trick for this).

			   User-written commands: here, dsconcat, renvarlab, xsvmat, gammafit,
			   grc1leg, and rscript (at least version 1.2.1, 27Sept2026 )
               (`ssc install` each once).
			   Code/helpers/developer_setup_stata.do.
               Google Drive mounted to D: (for get_assessment_from_gdrive.do).
               Oracle connection required to extract MRIP data.
			   Some R scripts that are called will copy files from Google Drive or write files to
			   Google Drive.
			   If you have not already connected to google drive,
			   run "Code/helpers/googledrivesetup.R".  If you do not the
			   the R scripts that use googledrive will fail ungracefully.

 Pipeline:     Step 0 / very top of the whole pipeline. Each toggle below runs
               one pre_sim script (execution order: README.md, "Running the
               Pipeline"); the final toggle hands off to
               Code/sim/R code wrapper.R for the simulation.

 Before running: this wrapper uses `here` to locate the project root, so you
   MUST change into the project directory first. A convenient pattern is to add
       global groundfishRDMdir "path to this project"
   to your profile do-file and run `cd "$groundfishRDMdir"` before this script.

 Data availability (projections are made for the next fishing year in Dec/Jan):
   - MRIP catch, effort and length data: most recent 6 waves.
   - Stock-assessment projection data: Jan 1 numbers-at-age (NAA) for the
     baseline year (historical rec. selectivity) and projection year
     (projected catch-at-length).
   - NEFSC trawl-survey data (recent years) used to build age-length keys.
   - MRIP source data come from Oracle


 THESE GLOBALS AND REGULATIONS MUST BE UPDATED EVERY YEAR (see Section B).
*******************************************************************************/

/******************************************************************************/
/******************************************************************************/
/* Section A: Directories, log, and seed */
/******************************************************************************/
/******************************************************************************/
/* `here' finds the project root. This only works if you have already cd'd into
   the project directory (see the "Before running" note in the header). */
here, nogit

do "${here}/Code/helpers/developer_setup_stata.do"
do "${here}/Code/helpers/confirm_prompt.do"
do "${here}/Code/helpers/print_settings.do"

global input_code_cd "${here}/Code/pre_sim"
global log_dir "${input_code_cd}/logs"
/* start log */
cap log close
local date_string = subinstr(trim("${S_DATE}"), ":" , "_", .)
local date_string = subinstr("`date_string'", " " , "_", .)
local time_string = subinstr(trim("${S_TIME}"), ":" , "_", .)
log using "${log_dir}\model_wrapper_log_`date_string'_`time_string'.smcl", replace

set varabbrev on
pause on

* adjust project paths based on user
global misc_data_cd "${gfdatadir}/miscellaneous"
global calib_catch_draws_cd "${gfdatadir}/calib_catch_draws"
global figure_cd  "${gfdatadir}/figures"

global log_dir "${input_code_cd}/logs"

/* make directories if necessary */
capture mkdir $misc_data_cd
capture mkdir $calib_catch_draws_cd
capture mkdir $figure_cd
capture mkdir $log_dir

timer clear 1        // Resets timer #1
timer on 1           // Starts timing

* set a global seed
global seed 8675309


/* is this the final data prep?
=1 for final data prep
=0 for prototyping
*/
local final_data_prep= 1
/* mrip default window 
=1 for to use the default mrip window (through wave 5 for groundfish)
=0 to override 
ignored if final_data_prep=1*/
local mrip_default_window=1




/******************************************************************************/
/******************************************************************************/
/* Section B: Year-specific global parameters (UPDATE EVERY YEAR) */
/******************************************************************************/
/******************************************************************************/


* add federal holidays, as these are considered "weekend" days by the MRIP and we need to account for this when estimating fishing effort at the month and kind-of-day level.   https://www.opm.gov/policy-data-oversight/pay-leave/federal-holidays/

* fed holidays in the calibration year. The intended intended use is:
*  <command> if $fed_holidays. It operates on the column "day"
global fed_holidays "inlist(day, td(11nov2025), td(27nov2025), td(25dec2025), td(01jan2026), td(19jan2026), td(16feb2026), td(25may2026), td(19jun2026), td(03jul2026), td(07sep2026), td(12oct2026))"

* fed holidays in the projection year. The intended use is:
* <command> if $fed_holidays_y2.  It operates on the column "day1"
global fed_holidays_y2 "inlist(day1, td(31may2027), td(18jun2027), td(05jul2027), td(06sep2027), td(11oct2027), td(11nov2027),  td(25nov2027),  td(24dec2027), td(01jan2028), td(17jan2028), td(21feb2028))"

* leap-year days here
global leap_yr_days "td(29feb2028)"

* set number of model iterations to create
global ndraws 101

* adjust 2022 survey trip costs to account for inflation (January 2022 - January 2026)

* source =https://www.bls.gov/data/inflation_calculator.htm
global inflation_expansion=1.16


/******************************************************************************/
/******************************************************************************/
/* Section C: MRIP year/wave globals and assessment-year globals */
/******************************************************************************/
/******************************************************************************/
global Fishery "groundfish" /* can be set to "groundfish" or "fluke". should match the casing of the drive folders */
global ManagementCycle 2027 /* the year for which we are setting regulations. In December of 2026, we are working on the management cycle for FY2027. this may cause other things downstream to break until the mrip data is released*/
global FesYear 2025  /* FES year from MRIP */

/*set mrip type either cal_2018 or cal_2026 */
global mrip_cal_type "cal_2018"

/*First and last mrip year in datapull*/
/* production */
global first_mrip_year 2024
global last_mrip_year 2026

global yr_wvs
/* assemble yr_wvs, used for subsetting*/
foreach year of numlist $first_mrip_year/$last_mrip_year {
	foreach w of numlist 1/6{
		global yr_wvs $yr_wvs `year'`w'
	}
}
di "$yr_wvs"


/* note the immmediate evaluation of the $ManagementCycle-1 expression with `=$ManagementCycle-1'*/

/*calibration year-waves. The next 5 globals will get picked up based on the MangementCycle.*/
global calibration_year "(year==`=$ManagementCycle-1' & inlist(wave, 1, 2, 3, 4, 5)) | (year==`=$ManagementCycle-2' & inlist(wave, 6))"  // last six waves of data  updated
global calibration_year_back "(year==`=$ManagementCycle-2' & inlist(wave, 1, 2, 3, 4, 5)) | (year==`=$ManagementCycle-3' & inlist(wave, 6))"  // six waves before that


/* calibration year starts on Nov 1 (wave 6) and end on oct 31 (wave 4 of next year)*/
global calibration_date_start mdy(11,1,`=$ManagementCycle-2')
global calibration_date_end mdy(10,31,`=$ManagementCycle-1')


/* projection year is groundfish fishing year (May 1 to April 30)
This runs May 1 of the ManagementCycle to April 30 of `ManagementCycle+1'
*/
global projection_date_start mdy(5,1,$ManagementCycle)
global projection_date_end mdy(4,30,`=$ManagementCycle+1')

/* set the baseline year and projection year numbers-at-age globals
used by catch_at_length_projection.do*/

global cod_NAA_base_year 2026
global hadd_NAA_base_year 2026
global cod_NAA_proj_year 2027
global hadd_NAA_proj_year 2027

/* set the starting year for the NEFSC trawl survey data pull (in catch_at_length_projection.do)
	 we aggregate these data across multiple years and use them to create age-length keys
	 I usually check how many observations are available across different choices of the starting year; we want sufficient data
	 but do not want to use historical data too far in the past.
used by catch_at_length_projection.do*/


/* MY to rewerite this based on SEASON and YEAR  probably something like the calibration_year global*/
global number_of_trawl_surveys 6



/******************************************************************************/
/* Section C2: If it is not a final data prep, this section can be used to rebuild the calibration_year global
and the mrip globals to get a different mrip window */

if (`mrip_default_window'==0 & `final_data_prep'==0) {
	global calibration_year "(year==`=$ManagementCycle-2' & inlist(wave, 1, 2, 3, 4, 5)) | (year==`=$ManagementCycle-3' & inlist(wave, 6))"  // last six waves of data  updated

	global calibration_date_start mdy(11,1,`=$ManagementCycle-3')
	global calibration_date_end mdy(10,31,`=$ManagementCycle-2')

	global first_mrip_year 2023
	global last_mrip_year 2025
	global yr_wvs
	/* assemble yr_wvs, used for subsetting*/
	foreach year of numlist $first_mrip_year/$last_mrip_year {
		foreach w of numlist 1/6{
			global yr_wvs $yr_wvs `year'`w'
		}
	}
	di "$yr_wvs"
}
/* END  JUST FOR TESTING */
/******************************************************************************/

/******************************************************************************/
/******************************************************************************/
/* Section D: Execution control (toggle each pipeline step on/off) */
/******************************************************************************/
/******************************************************************************/

// Control which modules to run (set to 0 to skip)
loc process_commercial_landings = 1      	    // Get commercial landings from Oracle
loc process_cod_assess =          1          	// Process Cod Assessment data
loc process_haddock_assess =      1             // Process Haddock Assessment data

loc get_assessment_from_gdrive =  1				// Pull Assessment OUTPUTs
loc get_mrip_oracle =             1  		    // Pull MRIP data.
loc get_fes_from_gdrive=          1				// get the fes data from google drive
loc get_mrip_site_list =          1     		// Pull MRIP site list.

loc get_svdbs_data = 			  1 			// Pull Survey data.

loc directed_trips_calibration =  1				// Estimate Directed Trips
loc survey_trip_costs = 		  1 		    // Create Distributions of costs per trip (run 1x)
loc estimate_angler_preferences = 1				// Create draw of angler preference parameters (run 1x)
loc calib_catch_per_trip_part1 =  1				// Part 1 of catch per trip
loc copula_modeling_calibration = 1				// Copula model in R
loc calib_catch_per_trip_part2 =  1				// Part 2 of catch per trip
loc compare_calib_data_to_MRIP =  1				// compare calibration output to MRIP
loc additional_angler_dems	=     1	     		// add additional angler demographics
loc catch_at_length_calibration=  1			   	// Generate baseline-year catch-at-length
loc catch_at_length_project=      1			    // Generate projection-year catch-at-length


loc get_fishery_choice_from_gdrive = 1			// Get files required for fishery choice model from gdrive (Lou=0 always)
loc estimate_fishery_choice_model=   1			// Estimate fishery choice model
loc prepare_fishery_choice_data=     1			// Generate data and parameters from fishery choice model

loc Rcodewrapper=                    1			// Run calibration routine in R


/********************* Push to google drive toggles*************************************/
/********************* (versions on main should be set to 0)****************************/
loc export_assess_to_gdrive = 1          // Export assessment to google drive
local assess_upload = "both"	    	 // arguments for uploading. Can be "cod", "haddock", or "both"
loc export_all_to_GDrive = 0             // Export calibration and all data to Google


/********************* Dashboard Toggles  *************************************/
/********************* (versions on main should be set to 0)****************************/

loc rdb_processing_catch_per_trip= 1  	  // prep data for dashboard
loc rdb_catch_at_length			 = 1      // Prep catch at length data for dashboard
loc rdb_directed_trips 			 = 1   	  // Prep directed trips data for dashboard

loc rdb_catch_at_len_to_drive 	 = 1 	      // Push catch at length data to google drive in R
loc rdb_catch_per_trip_to_drive  = 1 	  	  // Push to google drive in R
loc rdb_dtrips_to_drive 		 = 1 	      		  // Push directed trips data to google drive in R


/********************* Uncertainty Project Toggles *************************************/
/********************* (versions on main should be set to 0)****************************/
/***************************************************************************************/

**** Toggles to generate alternative data for the uncertainty project (1 = yes, 0 = no)
/* Be mindful that files are being overwritten with each test and some data needs resetting
prior to generating data for the next test. Eg, after testing mean directed trips, must rerun
directed_trips_calibration to replace directed_trip_draws.csv with original version before testing
median trips or another source of uncertainty. When not testing catch per trip uncertainty, must either
run copula_modeling_calibration or run copula_both but set manual species toggle to "none" in copula_both.R. */
global uncertain 0				/* Uncertainty project argument for passing into R code  */
local copula_both=0			    /* Copula model with ability to remove sampling uncertainty for testing catch per
								trip uncertainty (use manual toggle 'species_no_uncertainty' in the R script to select
								one or both species, or neither when testing the other uncertainty sources). Turn off
								copula_modeling_calibration local above to save time when copula_both=1 */
local projected_naa_uncertain=0   /* Removes uncertainty in numbers at age to examine catch at length uncertainty
									(Manually change species in code below to cod, haddock, or both in this line:
									do "$input_code_cd\projected_naa_uncertain.do" above step 10) */
local directed_trip_uncertain=0   /* Removes uncertainty in simulated directed trips (there's a manual
								    toggle in the do file to take median trips or mean trips).  */
local uncertain_loc=0			  /* save the alternative data in its own 'uncertainty' folders */

*Only TP can do the uncertainty project, this block of code sets all the uncertainty toggles to 0 if you are not TP:
if (inlist("$developer","TP")==0) {
	global uncertain=0
	local copula_both=0
	local projected_naa_uncertain=0
	local directed_trip_uncertain=0
	local uncertain_loc=0
}
/********************* End of Uncertainty Project Toggles *************************************/

/* toggle the local uncertain_loc to 1 to save the alternative data in its own 'uncertainty' folders
If the uncertain global is set to 1, make sure the local is set to 1 as well
Currently, only TP has the ability to set up the gfdatadirunc directory */
if `uncertain_loc' {
	global misc_data_cd "${gfdatadirunc}/miscellaneous"
	global calib_catch_draws_cd "${gfdatadirunc}/calib_catch_draws"
	global figure_cd  "${gfdatadirunc}/figures"

	capture mkdir $misc_data_cd
	capture mkdir $calib_catch_draws_cd
	capture mkdir $figure_cd
}

/********************* local and global verification *************************************/
/* if this is not the final data prep, short cut by setting ndraws=5
   Display all macros, but only have confirmations trig
*/
if (`final_data_prep'==0){
 	global ndraws 5
	display as input "Prototyping enabled. ndraws set to $ndraws. Overwrite or press <Enter> to continue: " _request(_user_ndraws)
	if (strtrim("`user_ndraws'") != "") global ndraws `user_ndraws' /* retain default if blank */
}

if (`final_data_prep')==1{
	confirm_prompt "Final data setup, ndraws set to $ndraws." 1
}

/*Print the global macro settings and prompt the user to verify*/
print_settings
/* calibration_year global macro */
confirm_prompt "Please verify that calibration year global is set properly."  `final_data_prep'

/* Management Cycle and calibration year macros */
confirm_prompt "Please verify first and last mrip years" `final_data_prep'

/* NAA years for cod and haddock:*/
confirm_prompt "Please verify that baseline and projection year NAA are properly set." `final_data_prep'

/* Calibration start and end dates, projection start and end dates:*/
confirm_prompt "Please verify that Calibration start and end dates, projection start and end dates are properly set." `final_data_prep'

/* Trawl Survey:*/
confirm_prompt "Please verify that the Trawl Survey Start year is properly set." `final_data_prep'

/* add a last check that the mangement year and mrip year and calibration years are aligned */
/* Use Unicode regex to find year== followed by 4 digits */
if ustrregexm("$calibration_year'", "year==([0-9]{4})") {
    local extracted_year = ustrregexs(1)
}
di as text "First year extracted from calibration_year global is `extracted_year'.  We expect to it to be `=$ManagementCycle-1'.

if ("`extracted_year'"!="`=$ManagementCycle-1'") {
	confirm_prompt "WARNING: calibration_year global is inconsistent with the ManagementCycle global. Something might be wrong." 1
}
else if("`extracted_year'"=="`=$ManagementCycle-1'"){
	di as text "Calibration_year global consistent with ManagementCycle global"
}


confirm_prompt "Everything is set. Last chance to reset globals." 1
/********************* end of local and global verification *************************************/


local executed_scripts ""
local skipped_scripts  ""

/******************************************************************************/
/******************************************************************************/
/* Section E: Run the pipeline (each step gated by its Section D toggle) */
/******************************************************************************/
/******************************************************************************/

/* Process cod and haddock assessment data */
if `process_commercial_landings' {
    di "Getting Commercial Landings"
	rscript using "$input_code_cd\process_commercial_landings.R"
	local executed_scripts `executed_scripts' process_commercial_landings.R
}
else {
	local skipped_scripts `skipped_scripts' process_commercial_landings.R
}
if `process_cod_assess' {
	di "Processing cod assessment"
	rscript using "$input_code_cd\process_cod_assessment_data.R", args($ManagementCycle $cod_NAA_proj_year)
	di "Cod assessment processed.  NAA for $cod_NAA_proj_year are in the input_data folder."

	local executed_scripts `executed_scripts' process_cod_assessment_data.R
}
else {
	local skipped_scripts `skipped_scripts' process_cod_assessment_data.R
}

if `process_haddock_assess'{
	di "Processing haddock assessment"
	rscript using "$input_code_cd\process_haddock_assessment_data.R", args($ManagementCycle $hadd_NAA_proj_year)
	di "Haddock assessment processed.  NAA for $hadd_NAA_proj_year are in the input_data folder."

	local executed_scripts `executed_scripts' process_haddock_assessment_data.R
}
else {
	local skipped_scripts `skipped_scripts' process_haddock_assessment_data.R
}


if `export_assess_to_gdrive' {
	di "Exporting assessment results for `assess_upload' stocks to gdrive"
	rscript using "$input_code_cd\export_assess_to_gdrive.R", args($Fishery $ManagementCycle `assess_upload')
	local executed_scripts `executed_scripts' export_assess_to_gdrive.R
}
else {
	local skipped_scripts `skipped_scripts' export_assess_to_gdrive.R
}




// 0) Pull Assessment data from google.

/* This code requires you to mount your google drive to D on your computer */
if `get_assessment_from_gdrive' {
	di "Pulling Assessment data from google"

	do "$input_code_cd\get_assessment_from_gdrive.do" $Fishery $ManagementCycle
	local executed_scripts `executed_scripts' get_assessment_from_gdrive.R
}
else {
	local skipped_scripts `skipped_scripts' get_assessment_from_gdrive.R
}

// 0) Pull MRIP data from Oracle (takes a while).




/* Paths to the tidied MRIP extracts (written by tidyup_mrip_data_fromR.do). */
global catchlist "$misc_data_cd/mrip_catch.dta"
global triplist  "$misc_data_cd/mrip_trip.dta"
global b2list  "$misc_data_cd/mrip_size_b2.dta"
global sizelist  "$misc_data_cd/mrip_size.dta"



if `get_mrip_oracle' {
  	di "Pulling MRIP data from oracle, this takes a few minutes"
	rscript using "$input_code_cd\get_mrip_oracle.R", args($mrip_cal_type $first_mrip_year $last_mrip_year)
  	di "Tidying up MRIP data"
  	do "$input_code_cd\tidyup_mrip_data_fromR.do"
	local executed_scripts `executed_scripts' tidyup_mrip_data_fromR.do get_mrip_oracle.R
}
else {
	local skipped_scripts `skipped_scripts' tidyup_mrip_data_fromR.do get_mrip_oracle.R
}
if `get_fes_from_gdrive' {
  	di "Copying FES from Google Drive "
	do "$input_code_cd\get_fes_from_gdrive.do" $Fishery $ManagementCycle $FesYear
  	di "FES Files copied from Google Drive "

}





if `get_mrip_site_list' {
  	di "Pulling MRIP site list from oracle"
	rscript using "$input_code_cd\get_mrip_site_list.R"
	local executed_scripts `executed_scripts' get_mrip_site_list.R
}
else {
	local skipped_scripts `skipped_scripts' get_mrip_site_list.R
}



if `get_svdbs_data' {
  	di "Pulling SVDBS data from  oracle"
	rscript using "$input_code_cd\get_svdbs_data.R", args($number_of_trawl_surveys)
	local executed_scripts `executed_scripts' get_svdbs_data.R
}
else {
	local skipped_scripts `skipped_scripts' get_svdbs_data.R
}





// 2) Estimate directed trips at the month, mode, kind-of day level

if `directed_trips_calibration' {
	di "Estimating Directed trips"
	*This file calls "set_regulations.do". In it you must enter the SQ regulations in the calibration and projection year.
	*THIS NEEDS TO BE ADJUSTED EVERY YEAR.
	do "$input_code_cd\directed_trips_calibration.do"
	local executed_scripts `executed_scripts' directed_trips_calibration.R
}
else {
	local skipped_scripts `skipped_scripts' directed_trips_calibration.R
}


// 2b) Remove uncertainty in simulated trips for the uncertainty project
if `directed_trip_uncertain' {
	di "Collapsing Directed trips"
	do "$input_code_cd\directed_trip_uncertain.do"
	di "Directed trips prepped for uncertainty project"
 	local executed_scripts `executed_scripts' directed_trip_uncertain.do
}
else {
	local skipped_scripts `skipped_scripts' directed_trip_uncertain.do
}

		//Process directed trips and format it for the rec dashboard
if `rdb_directed_trips'{
   	di "Processing and formatting directed trips for dashboard"
	do "$input_code_cd\rdb_directed_trips.do"
	local executed_scripts `executed_scripts' rdb_directed_trips.do
}
else {
    local skipped_scripts `skipped_scripts' rdb_directed_trips.do
}
		//run this script in R to read in the directed trips processed for the rec dashboard, save it as an Rds, and push it to Google Drive
if `rdb_dtrips_to_drive'{
    di "Pushing rec dashboard catch at length data to gdrive using R"
	rscript using "$input_code_cd\rdb_dtrips_to_drive.R" , args("$Fishery" $ManagementCycle)
	local executed_scripts `executed_scripts' rdb_dtrips_to_drive.R
}
else {
   local skipped_scripts `skipped_scripts' rdb_dtrips_to_drive.R
}

// 3) Create distributions of costs per trip across strata - only needs to be run once
if `survey_trip_costs' {
	di "Creating distributions of cost per trip"
	do "$input_code_cd\survey_trip_costs.do"
	local executed_scripts `executed_scripts' survey_trip_costs.do
}
else {
	local skipped_scripts `skipped_scripts' survey_trip_costs.do
}

// 4) Create draw of angler preference parameters - only needs to be run once
if `estimate_angler_preferences' {
	di "Creating draws of angler preference parameters"
	do "$input_code_cd\estimate_angler_preferences.do"
	local executed_scripts `executed_scripts' estimate_angler_preferences.do
}
else {
	local skipped_scripts `skipped_scripts' estimate_angler_preferences.do
}

// 5) Estimate catch-per-trip at the month and mode level
		//a) compute mean catch-per-trip and standard error, imputing standard errors from historical data when they are missing.
if `calib_catch_per_trip_part1' {
	di "Estimate catch-per-trip at the month and mode level"
	do "$input_code_cd\calibration_catch_per_trip_part1.do"
	local executed_scripts `executed_scripts' calibration_catch_per_trip_part1.do
}
else {
	local skipped_scripts `skipped_scripts' calibration_catch_per_trip_part1.do
}
//b) use copula model (in R) to simulate harvest and discards per-trip
if `copula_modeling_calibration' {
	/* this takes a while and will look like it's hung. it's not */
   	di "Estimating copula in R. This takes a while and will look like it's hung"
	rscript using "$input_code_cd\copula_modeling_calibration.R", args($ndraws)
	local executed_scripts `executed_scripts' copula_modeling_calibration.R
}
else {
	local skipped_scripts `skipped_scripts' copula_modeling_calibration.R
}

if `copula_both' {
    /* this takes a while and will look like it's hung. it's not */
    di "Estimating uncertainty copula in R. This takes a while and will look like it's hung"
	rscript using "$input_code_cd\copula_both.R", args($ndraws $uncertain)
	local executed_scripts `executed_scripts' copula_both.R
}
else {
	local skipped_scripts `skipped_scripts' copula_both.R
}
		//c) generate estimates of simulated total harvest based on random draws of catch-per-trip and directed trips
if `calib_catch_per_trip_part2' {
   	di "Generating estimates of simulated total harvest based on random draws"
	do "$input_code_cd\calibration_catch_per_trip_part2.do"
	local executed_scripts `executed_scripts' calibration_catch_per_trip_part2.do
}
else {
	local skipped_scripts `skipped_scripts' calibration_catch_per_trip_part2.do
}

// 6) compare calibration output to MRIP, and retain total simulated harvest and discards to apply to the baseline catch-at-length distribution
if `compare_calib_data_to_MRIP' {
   	di "Comparing calibration output to MRIP"
	cd $here
	do "$input_code_cd\compare_calibration_data_to_MRIP.do"
	local executed_scripts `executed_scripts' compare_calibration_data_to_MRIP.do
}
else {
	local skipped_scripts `skipped_scripts' compare_calibration_data_to_MRIP.do
}

// 7) Process catch-per-trip and format it for the rec dashboard
if `rdb_processing_catch_per_trip'{
    di "Processing and formatting catch-per-trip for dashboard"
	do "$input_code_cd\rdb_processing_catch_per_trip.do"
	local executed_scripts `executed_scripts' rdb_processing_catch_per_trip.do
}
else {
	local skipped_scripts `skipped_scripts' rdb_processing_catch_per_trip.do
}

		//run this script in R to read in the catch per trip processed for the rec dashboard, save it as an Rds, and push it to Google Drive
if `rdb_catch_per_trip_to_drive'{
   	di "Pushing rec dashboard data to gdrive using R"
	rscript using "$input_code_cd\rdb_catch_per_trip_to_drive.R", args("$Fishery" $ManagementCycle)
	local executed_scripts `executed_scripts' rdb_catch_per_trip_to_drive.R
}
else {
	local skipped_scripts `skipped_scripts' rdb_catch_per_trip_to_drive.R
}

// 8) add additional angler demographics based on results of utility model
if `additional_angler_dems'{
   	di "Adding additional angler demographics"
	do "$input_code_cd\additional_angler_dems.do"
	local executed_scripts `executed_scripts' additional_angler_dems.do
}
else {
	local skipped_scripts `skipped_scripts' additional_angler_dems.do
}

// 9) Generate baseline-year catch-at-length, using the simulated harvest/discard totals from step 5
if `catch_at_length_calibration'{
    di "Generating baseline catch-at-length"
	do "$input_code_cd\catch_at_length_calibration.do"
	local executed_scripts `executed_scripts' catch_at_length_calibration.do
}
else {
	local skipped_scripts `skipped_scripts' catch_at_length_calibration.do
}

// Re-write projected NAA files for uncertainty project
if `projected_naa_uncertain' {
  di "Estimating uncertainty project NAA "
  do "$input_code_cd\projected_naa_uncertain.do" cod 	//here put in cod, haddock or both for which species to set deterministic in projected catch at length
 	di "NAA overwritten to examine projected catch at length uncertainty"
 	local executed_scripts `executed_scripts' projected_naa_uncertain.do
	}
else {
   local skipped_scripts `skipped_scripts' projected_naa_uncertain.do
}

// 10) Generate projection-year catch-at-length, incorporating the stock assessment data
if `catch_at_length_project'{
	di "Generating projection year catch-at-length"
	do "$input_code_cd\catch_at_length_projection.do"
	local executed_scripts `executed_scripts' catch_at_length_projection.do
	}
else {
   local skipped_scripts `skipped_scripts' catch_at_length_projection.do
}


		//Process catch at length and format it for the rec dashboard
if `rdb_catch_at_length'{
   	di "Processing and formatting catch-at-length for dashboard"
	do "$input_code_cd\rdb_catch_at_length.do"
	local executed_scripts `executed_scripts' rdb_catch_at_length.do
}
else {
    local skipped_scripts `skipped_scripts' rdb_catch_at_length.do
}

		//run this script in R to read in the catch at length processed for the rec dashboard, save it as an Rds, and push it to Google Drive
if `rdb_catch_at_len_to_drive'{
    di "Pushing rec dashboard catch at length data to gdrive using R"
	rscript using "$input_code_cd\rdb_catch_at_len_to_drive.R", args("$Fishery" $ManagementCycle)
	local executed_scripts `executed_scripts' rdb_catch_at_len_to_drive.R
}
else {
   local skipped_scripts `skipped_scripts' rdb_catch_at_len_to_drive.R
}



// 11a) Get fishery choice data from gdrive
/* This code requires you to mount your google drive to D on your computer */
if `get_fishery_choice_from_gdrive' {
	di "Getting fishery choice data from Gdrive"
	do "$input_code_cd\get_fishery_choice_data_from_gdrive.do" $Fishery $ManagementCycle
	local executed_scripts `executed_scripts' get_fishery_choice_data_from_gdrive.do
}
else {
	local skipped_scripts `skipped_scripts' get_fishery_choice_data_from_gdrive.do
}


// 11b) Estimate fishery choice model
if `estimate_fishery_choice_model'{
	di "Estimate fishery choice model"
	do "$input_code_cd\estimate_fishery_choice_model.do"
	local executed_scripts `executed_scripts' estimate_fishery_choice_model.do


	}
else {
   local skipped_scripts `skipped_scripts' estimate_fishery_choice_model.do

}

// 11c) Generate fishery choice model data and parameters which feed into projection
if `prepare_fishery_choice_data'{
	di "Preparing fishery choice data"
	do "$input_code_cd\prepare_fishery_choice_data.do"
	local executed_scripts `executed_scripts' prepare_fishery_choice_data.do

	do "$input_code_cd\predict_fishery_choice_probabilities.do"
	local executed_scripts `executed_scripts' predict_fishery_choice_probabilites.do

	}
else {
   local skipped_scripts `skipped_scripts' prepare_fishery_choice_data.do
   local skipped_scripts `skipped_scripts' predict_fishery_choice_probabilites.do

}
di "The calibration and projection routines can now be run in R "



// 12) Run the calibration routine in R, export files to Google Drive
if `Rcodewrapper'{
	di "Running calibration routine in R"
	cd $here
		  rscript using "$here\Code\sim\R_code_wrapper.R", args($ndraws $uncertain)
	local executed_scripts `executed_scripts' R_code_wrapper.R
	}
else {
   local skipped_scripts `skipped_scripts' R_code_wrapper.R
}
/* if this fails, you might need to remove the double quotes around $Fishery */
if `export_all_to_GDrive'{
di "Exporting calibration outputs to Google Drive ..."
  rscript using "$here\Code\sim\export_all_to_GDrive.R", args("$Fishery" $ManagementCycle $ndraws $uncertain)
	local executed_scripts `executed_scripts' export_all_to_GDrive.R
	}
else {
  local skipped_scripts `skipped_scripts' export_all_to_GDrive.R
  di "Export complete."
}

if (`projected_naa_uncertain' & "$developer"=="TP"){
	di "Resetting Assessment data from google"

	do "$input_code_cd\get_assessment_from_gdrive.do" $Fishery $ManagementCycle
	local executed_scripts `executed_scripts' AssesmentReset
}

display "model_wrapper.do: Stata pre-simulation stage complete."


/*******************************************************
wrap up
*******************************************************/

/* Print the scripts that were run */

di "These scripts were run:"
quietly foreach l of local executed_scripts{
	noisily di as text "`l': RUN"
}

/* Print the scripts that were not run */
di "These scripts were not run:"
quietly foreach l of local skipped_scripts{
	noisily di as text "`l': NOT RUN"
}

/* Print some Global settings */

if `final_data_prep'==1{
	di as text "Final Data prep set to ON"
}
else if `final_data_prep'==0{
	di as text "Final Data prep set to OFF"
}


print_settings

timer off 1          // Stops timing
timer list 1         // Displays elapsed time in seconds


log close

