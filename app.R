################################################################################
################################################################################
# Script:  app.R
#
# Purpose: Shiny front end for the Western Gulf of Maine cod/haddock
#          Recreational Decision Support Tool. It does two separable jobs:
#          (1) browse results of model runs that have already finished -- a
#              sortable regulations/mortality table plus a cod-vs-haddock
#              mortality scatter and optional supplemental figures; and
#          (2) let a user compose a new set of regulations (seasons, bag
#              limits, minimum sizes by species and mode), write them to
#              saved_regs/, and enqueue a job so the model is run elsewhere.
#          The app itself never runs the simulation -- see Dependencies.
#
# Inputs:  output/*.csv       -- long-format results, one file per policy run,
#                                with columns season, mode, metric, value,
#                                iteration, policy_name. Species is encoded in
#                                the metric name (e.g. tot_keep_cod_weight_lb_new)
#          saved_regs/*.csv   -- regulation sets previously submitted through
#                                this app (run_name, input, value)
#          Environment variable GROUNDFISH_AZURE_STORAGE_QUEUE_URL -- a SAS
#                                URL for the Azure Storage queue that the
#                                model worker listens on
#
# Outputs: saved_regs/regs_<Run_Name>.csv -- the regulations the user composed
#          One Azure Storage queue message naming that run
#
# Dependencies: A separate worker process consumes the queue and executes the
#          projection (Run_Model.R / RecDST/model_run.R), writing results back
#          into output/. Nothing in this file triggers that work directly, so
#          the Results page stays unchanged until the worker finishes and the
#          user clicks "Update" (which reloads the page).
#
# Pipeline: Terminal, user-facing layer. Everything it reads is produced
#          upstream by the Stata pre_sim scripts -> R sim scripts chain
#          (see README.md, "Data Flow Summary").
################################################################################
################################################################################

library(shiny)
library(shinyjs)

################################################################################
################################################################################
# Section A: User interface
################################################################################
################################################################################
ui <- fluidPage(
  useShinyjs(),

  # ---- NOAA branding: colors, fonts, header/footer styling ---------------
  # NOAA's official palette (per NOAA Digital Communications brand guidance):
  #   NOAA blue  #0085CA, NOAA dark blue #003087, NOAA gray #6D6E70.
  # These rules only restyle existing elements (tabs, buttons, header/footer);
  # no inputs, ids, or server logic are touched.
  tags$head(
    tags$style(HTML("
      body { font-family: 'Public Sans', 'Segoe UI', Arial, sans-serif; }

      .noaa-header {
        background-color: #003087;
        color: #ffffff;
        padding: 12px 20px;
        display: flex;
        align-items: center;
        gap: 16px;
        margin: -15px -15px 20px -15px; /* bleed to the edge of fluidPage's default padding */
      }
      .noaa-header img { height: 60px; }
      .noaa-header .noaa-title-block { line-height: 1.25; }
      .noaa-header .noaa-title-block .agency-line {
        font-size: 13px;
        letter-spacing: 0.03em;
        text-transform: uppercase;
        color: #B0C8E8;
      }
      .noaa-header .noaa-title-block .app-title {
        font-size: 20px;
        font-weight: 700;
      }

      /* Tabs and buttons picked up in NOAA blue instead of Bootstrap default */
      .nav-tabs > li.active > a, .nav-tabs > li.active > a:focus, .nav-tabs > li.active > a:hover {
        color: #003087;
        font-weight: 600;
        border-top: 3px solid #0085CA;
      }
      .btn-default, .btn { background-color: #0085CA; color: #ffffff; border-color: #0085CA; }
      .btn-default:hover, .btn:hover { background-color: #003087; color: #ffffff; border-color: #003087; }

      .noaa-footer {
        margin-top: 30px;
        padding: 15px 20px;
        background-color: #f1f1f1;
        border-top: 4px solid #0085CA;
        color: #333333;
        font-size: 12px;
        text-align: center;
      }
    "))
  ),

  # NOAA masthead: logo + agency name + app title, replacing the plain
  # titlePanel() that was here before.
  div(class = "noaa-header",

      tags$img(src = "https://www.fisheries.noaa.gov/themes/custom/noaa_components/images/fisheries_header_logo_jul2019.png",
               alt = "NOAA logo"),
      div(class = "noaa-title-block",
          div(class = "agency-line", "National Oceanic and Atmospheric Administration"),
          div(class = "app-title", "Western Gulf of Maine Cod and Haddock Recreational Fisheries Decision Support Tool")
      )
  ),
  # Two tabs: a read-only summary of completed runs, then the form used to
  # compose and submit a new run.
  tabsetPanel(
    tabPanel("Cod and Haddock Model Summary",
             shiny::tags$p(
               "This page summarizes and compares model projections across policy alternatives.",
               style = "margin-top: 25px;"
             ),
             p("Use the selector to filter policies and hover over plot points for policy-specific projections." ,
               shiny::tags$br(),"When included in the selection, the status quo (SQ; no change in regulations) is labeled in each plot."),
             p("Unless noted, values are medians across 101 simulation iterations." ,
               shiny::tags$br(), '"% under ACL" is the share of iterations in which mortality was below the species’ sub-ACL.'),

             shiny::tags$p(
               "Policy regulations and rec. mortality summaries are listed in the table below the figures.",
               style = "margin-bottom: 40px;"
             ),
             #  p("The first figure shows model projections of total cod and haddock recreational mortality, with reference lines for each
             #     species' sub-ACL."),
             # p("You can view other model outputs like projected economic effects to anglers,
             #     each species' harvest:total mortaliy ratio, and projected trips by clicking Supplemental Figures check box."),
             # p("The table at the bottom contains the management measures associated with each policy alternative."),

             shinyjs::useShinyjs(),
             shinyjs::extendShinyjs(text = "shinyjs.refresh_page = function() { location.reload(); }", functions = "refresh_page"),
             actionButton("updatedat", "Update"),

             shiny::checkboxInput("totCatchAll", "Display all policy alternatives", value = TRUE),
             shiny::selectizeInput(
               "totCatchPolicies",
               "Choose policy alternative",
               choices = NULL,
               multiple = TRUE,
               options = list(placeholder = "Select one or more policy alternatives")
             ),
             shiny::div(
               class = "help-block",
               style = "margin-top: 0; margin-bottom: 20;",
               "Selecting alternatives turns off “Display all policy alternatives”. Click “Apply selection” to update the figures."
             ),
             # Figures only change when this button is clicked, so picking several
             # policies from the list doesn't redraw the plots after each one.
             shiny::div(
               style = "margin-bottom: 20px;",
               actionButton("applyPolicies", "Apply selection")
             ),
             plotly::plotlyOutput("totCatch", width = "1100px", height = "650px"),

             shiny::div(
               style = "margin-bottom: 25px;",
               shiny::checkboxGroupInput(
                 inputId = "fig",
                 label = shiny::tags$span(
                   "Supplemental Figures",
                   style = "font-size: 18px; font-weight: bold; color: #000;"
                 ),
                 choiceNames = list(
                   tagList(
                     "Economic effects on anglers (CV)",
                     tags$a(
                       icon("circle-info"),
                       href = "https://github.com/kimberly-bastille/groundfishRDM/blob/main/docs/USER_GUIDE_GROUNDFISH.md#Understanding-Compensating-Variation",
                       target = "_blank",
                       title = "Learn more about CV (compensating variation)",
                       style = "margin-left: 1px; color: #337ab7;"
                     )
                   ),
                   #"Discards",
                   "Harvest-to-total mortality ratio",
                   "Trips"
                 ),
                 choiceValues = list("CV", "Harvest",  "Trips"),
                 inline = TRUE
               )),


             uiOutput("addCVCod"),
             uiOutput("addCVHad"),
             uiOutput("addReleaseCod"),
             uiOutput("addReleaseHad"),
             uiOutput("addHarvMort"),
             #uiOutput("addTripsCod"),
             #uiOutput("addTripsHad"),
             uiOutput("addTrips"),
             DT::DTOutput(outputId = "DTout")),


    tabPanel( "Regulation Selection",
              div(
                "Use this page to set the regulations for the policy you would like to simulate. Status Quo regulations are pre-loaded.",
                style = "color: black; font-weight: normal; margin-bottom: 20px; margin-top: 20px;"
              ),
              shiny::textInput(
                "Run_Name",
                shiny::tags$span(
                  "Name the policy with your initials and a number (ex. AB1).",
                  style = "font-weight: bold; white-space: nowrap;"
                )
              ),

              div(
                style = "margin-bottom: 40px; margin-top: 20px;",
                actionButton("runmeplease", "Run Me"),
                div(style = "margin-top: 15px; font-weight: bold;",
                    textOutput("displaymessage"))
              ),

              fluidRow(
                column(6,
                       titlePanel("Cod"),
                       dateRangeInput(inputId = "CodFH_seas1", label = "For Hire Season 1",
                                      min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                      start = as.Date("2027-09-01"), end = as.Date("2027-10-31")),
                       fluidRow(
                         column(4,
                                numericInput(inputId = "CodFH_1_bag", label = "Bag Limit",
                                             min = 0, max = 100, value = 1)),
                         column(5,
                                sliderInput(inputId = "CodFH_1_len", label = "Min Length",
                                            min = 15, max = 30, value = 23, step = 1))),

                       dateRangeInput(inputId = "CodPR_seas1", label = "Private Season 1",
                                      min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                      start = as.Date("2027-09-01"), end = as.Date("2027-10-31")),
                       fluidRow(
                         column(4,
                                numericInput(inputId = "CodPR_1_bag", label = "Bag Limit",
                                             min = 0, max = 100, value = 1)),
                         column(5,
                                sliderInput(inputId = "CodPR_1_len", label = "Min Length",
                                            min = 15, max = 30, value = 23, step = 1))),

                       actionButton("CODaddSeason", "Add Season"),
                       shinyjs::hidden(div(id = "CodSeason2",
                                           dateRangeInput(inputId = "CodFH_seas2", label = "For Hire Season 2",
                                                          min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                                          start = as.Date("2028-01-01"), end = as.Date("2028-01-01")),
                                           fluidRow(
                                             column(4,
                                                    numericInput(inputId = "CodFH_2_bag", label = "Bag Limit",
                                                                 min = 0, max = 20, value = 0)),
                                             column(6,
                                                    sliderInput(inputId = "CodFH_2_len", label = "Min Length",
                                                                min = 15, max = 25, value = 23, step = 1))),
                                           dateRangeInput(inputId = "CodPR_seas2", label = "Private Season 2",
                                                          min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                                          start = as.Date("2028-01-01"), end = as.Date("2028-01-01")),
                                           fluidRow(
                                             column(4,
                                                    numericInput(inputId = "CodPR_2_bag", label = "Bag Limit",
                                                                 min = 0, max = 20, value = 0)),
                                             column(6,
                                                    sliderInput(inputId = "CodPR_2_len", label = "Min Length",
                                                                min = 15, max = 25, value = 23, step = 1)))))),
                column(6,
                       titlePanel("Haddock"),
                       dateRangeInput(inputId = "HadFH_seas1", label = "For Hire Season 1",
                                      min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                      start = as.Date("2027-05-01"), end = as.Date("2028-02-29")),
                       fluidRow(
                         column(4,
                                numericInput(inputId = "HadFH_1_bag", label = "Bag Limit",
                                             min = 0, max = 100, value = 15)),
                         column(5,
                                sliderInput(inputId = "HadFH_1_len", label = "Min Length",
                                            min = 15, max = 30, value = 17, step = 1))),

                       dateRangeInput(inputId = "HadPR_seas1", label = "Private Season 1",
                                      min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                      start = as.Date("2027-05-01"), end = as.Date("2028-02-29")),
                       fluidRow(
                         column(4,
                                numericInput(inputId = "HadPR_1_bag", label = "Bag Limit",
                                             min = 0, max = 100, value = 15)),
                         column(5,
                                sliderInput(inputId = "HadPR_1_len", label = "Min Length",
                                            min = 15, max = 30, value = 17, step = 1))),

                       dateRangeInput(inputId = "HadFH_seas2", label = "For Hire Season 2",
                                      min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                      start = as.Date("2028-04-01"), end = as.Date("2028-04-30")),
                       fluidRow(
                         column(4,
                                numericInput(inputId = "HadFH_2_bag", label = "Bag Limit",
                                             min = 0, max = 100, value = 15)),
                         column(5,
                                sliderInput(inputId = "HadFH_2_len", label = "Min Length",
                                            min = 15, max = 30, value = 17, step = 1))),

                       dateRangeInput(inputId = "HadPR_seas2", label = "Private Season 2",
                                      min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                      start = as.Date("2028-04-01"), end = as.Date("2028-04-30")),
                       fluidRow(
                         column(4,
                                numericInput(inputId = "HadPR_2_bag", label = "Bag Limit",
                                             min = 0, max = 100, value = 15)),
                         column(5,
                                sliderInput(inputId = "HadPR_2_len", label = "Min Length",
                                            min = 15, max = 30, value = 17, step = 1))),

                       actionButton("HADaddSeason", "Add Season"),
                       shinyjs::hidden(div(id = "HadSeason3",
                                           dateRangeInput(inputId = "HadFH_seas3", label = "For Hire Season 3",
                                                          min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                                          start = as.Date("2028-01-01"), end = as.Date("2028-01-01")),
                                           fluidRow(
                                             column(4,
                                                    numericInput(inputId = "HadFH_3_bag", label = "Bag Limit",
                                                                 min = 0, max = 20, value = 0)),
                                             column(6,
                                                    sliderInput(inputId = "HadFH_3_len", label = "Min Length",
                                                                min = 15, max = 30, value = 17, step = 1))),
                                           dateRangeInput(inputId = "HadPR_seas3", label = "Private Season 3",
                                                          min = as.Date("2027-05-01"), max = as.Date("2028-04-30"),
                                                          start = as.Date("2028-01-01"), end = as.Date("2028-01-01")),
                                           fluidRow(
                                             column(4,
                                                    numericInput(inputId = "HadPR_3_bag", label = "Bag Limit",
                                                                 min = 0, max = 20, value = 0)),
                                             column(6,
                                                    sliderInput(inputId = "HadPR_3_len", label = "Min Length",
                                                                min = 15, max = 30, value = 17, step = 1)))))))
    )),

  # NOAA/DOC attribution footer. NOAA's emblem-usage guidance requires the
  # agency name and "U.S. Department of Commerce" to accompany any use of the
  # logo, so that text lives here rather than only in the header.
  div(class = "noaa-footer",
      "National Oceanic and Atmospheric Administration", tags$br(),
      "U.S. Department of Commerce"
  )
)

################################################################################
################################################################################
# Section B: Server -- shared data access and constants
################################################################################
################################################################################

server <- function(input, output, session){

  library(magrittr)
  library(ggplot2)
  #library(webshot)

  # There is no incremental refresh: "Update" reloads the whole browser page,
  # which re-evaluates outputs() and so picks up any result files the worker
  # has written since the session started.

  # observeEvent(input$runmeplease, {
  #   output$displaymessage <- renderText(paste0("Policy ", input$Run_Name, " saved - your model run has been queued. ..."))
  # })

  # observeEvent(input$runmeplease, {
  #   policy_name <- input$Run_Name   # captured once, at click time
  #   output$displaymessage <- renderText(
  #     paste0("Policy ", policy_name, " saved - your model run has been queued. ",
  #            "Be sure to change the policy name before submitting again.")
  #   )
  # })

  library(magrittr)
  library(ggplot2)
  #library(webshot)

  # There is no incremental refresh: "Update" reloads the whole browser page,
  # which re-evaluates outputs() and so picks up any result files the worker
  # has written since the session started.
  observeEvent(input$updatedat,{
    print("updating")
    shinyjs::js$refresh_page();
  })



  #' @title Read all completed model results
  #' @description Stacks every CSV in output/ into one long-format table. Each
  #'   file is one model run; the run identifier travels in the files' own
  #'   "policy_name" column, so no filename parsing is needed. There is no
  #'   species column: species is part of the metric name (e.g.
  #'   "tot_keep_cod_weight_lb_new"), and results are split by season
  #'   (summer/winter) and mode (fh/pr/"all modes").
  #' @return A data.table with columns season, mode, metric, value, iteration,
  #'   policy_name.
  outputs <- reactive({
    fnames <- list.files(path=here::here("output/"),pattern = "*.csv",full.names = T)



    # fnames2 derives a run_name from the filename but is never used
    # downstream; superseded by the "model" column carried inside each file.
    fnames2<- as.data.frame(fnames) %>%
      tidyr::separate(fnames, into = c("a", "b"), sep = "_") %>%
      dplyr::mutate(b = ifelse(stringr::str_detect(b, "202501"),  "NA", b),
                    c=c(1:nrow(.)),
                    run_name = dplyr::case_when(b != "NA" ~ b, TRUE ~ as.character(c))) %>%
      dplyr::select(run_name)

    df <- fnames %>%
      purrr::map_df(~data.table::fread(.,stringsAsFactors=F,check.names=T,strip.white=T))

    return(df)
  })

  shiny::observeEvent(outputs(), {
    dat <- outputs()
    shiny::req("policy_name" %in% names(dat))

    policies <- sort(unique(stats::na.omit(as.character(dat$policy_name))))

    shiny::updateSelectizeInput(
      session, "totCatchPolicies",
      choices = policies,
      selected = character(0),
      server = TRUE
    )
  })


  shiny::observeEvent(input$totCatchPolicies, {
    if (length(input$totCatchPolicies) > 0) {
      shiny::updateCheckboxInput(session, "totCatchAll", value = FALSE)
    }
  }, ignoreInit = TRUE)

  # The policy filter the figures actually use. It changes only when the user
  # clicks "Apply selection" (or re-checks "Display all policy alternatives"),
  # not every time a policy is added to or removed from the list.
  applied <- shiny::reactiveValues(all = TRUE, policies = character(0))

  shiny::observeEvent(input$applyPolicies, {
    applied$all      <- isTRUE(input$totCatchAll)
    applied$policies <- input$totCatchPolicies
  })

  # Re-checking "Display all" is a deliberate choice, so it takes effect
  # immediately. Unchecking it (which happens automatically when a policy is
  # picked) waits for "Apply selection".
  shiny::observeEvent(input$totCatchAll, {
    if (isTRUE(input$totCatchAll)) applied$all <- TRUE
  }, ignoreInit = TRUE)

  #' @title Point labels for the scatter plots
  #' @description Only the status quo (SQ) is labeled, whenever it is in the
  #'   plotted data. Selected policies are not labeled; hover a point to see
  #'   its policy name.
  #' @param policy_name Vector of policy names from the plotted data.
  #' @return Character vector of labels, NA where no label should be drawn.
  point_label <- function(policy_name) {
    policy_name <- as.character(policy_name)
    ifelse(policy_name == "SQ", policy_name, NA_character_)
  }

  #' @title Per-iteration summaries, built once per session
  #' @description Every figure starts from the same few aggregations of the
  #'   long results table (filter to "all modes", sum across seasons within a
  #'   policy and iteration). They are done here once, when outputs() is first
  #'   read, instead of inside each figure on every "Apply selection". Applying
  #'   a selection then only filters these small tables (about one row per
  #'   policy x iteration x species).
  #' @return A list:
  #'   policies -- every policy_name in the results;
  #'   mort  -- policy_name, species, iteration, Value: total mortality
  #'            (harvest + dead discards) in metric tons;
  #'   harv  -- policy_name, iteration, species, mode, harv_mort: harvest
  #'            weight in metric tons;
  #'   cv    -- policy_name, iteration, CV: compensating variation in dollars;
  #'   trips -- policy_name, iteration, trips: number of directed trips.
  iter_tables <- shiny::reactive({
    dat <- outputs()
    all_modes <- dat %>% dplyr::filter(mode == "all modes")

    mort <- all_modes %>%
      dplyr::filter(metric %in% c("tot_keep_cod_weight_lb_new", "tot_discmort_cod_weight_lb_new",
                                  "tot_keep_hadd_weight_lb_new", "tot_discmort_hadd_weight_lb_new")) %>%
      dplyr::mutate(species = stringr::str_extract(metric, "cod|hadd")) %>%
      dplyr::group_by(policy_name, species, iteration) %>%
      dplyr::summarise(Value = sum(as.numeric(value)), .groups = "drop") %>%
      dplyr::mutate(Value = Value * lb_to_mt())

    harv <- all_modes %>%
      dplyr::filter(metric %in% c("tot_keep_cod_weight_lb_new", "tot_keep_hadd_weight_lb_new")) %>%
      dplyr::mutate(species = stringr::str_extract(metric, "cod|hadd")) %>%
      dplyr::group_by(policy_name, iteration, species, mode) %>%
      dplyr::summarise(harv_mort = sum(as.numeric(value)) * lb_to_mt(), .groups = "drop")

    cv <- all_modes %>%
      dplyr::filter(metric == "CV") %>%
      dplyr::group_by(policy_name, iteration) %>%
      dplyr::summarise(CV = sum(as.numeric(value)), .groups = "drop")

    trips <- all_modes %>%
      dplyr::filter(metric == "n_trips_alt") %>%
      dplyr::group_by(policy_name, iteration) %>%
      dplyr::summarise(trips = sum(as.numeric(value), na.rm = TRUE), .groups = "drop")

    list(policies = unique(stats::na.omit(as.character(dat$policy_name))),
         mort = mort, harv = harv, cv = cv, trips = trips)
  })

  #' @title The per-iteration tables, filtered to the applied selection
  #' @description Same filter as before (policy_name in the applied list), but
  #'   applied to the small summary tables rather than the full results.
  plot_tables <- shiny::reactive({
    tabs <- iter_tables()

    if (!isTRUE(applied$all)) {
      shiny::validate(
        shiny::need(
          length(applied$policies) > 0,
          "Select one or more policy alternatives and click 'Apply selection', or check 'Display all policy alternatives'."
        )
      )
      shiny::validate(
        shiny::need(any(applied$policies %in% tabs$policies),
                    "No matching policy alternatives were found.")
      )

      for (nm in c("mort", "harv", "cv", "trips")) {
        tabs[[nm]] <- tabs[[nm]] %>%
          dplyr::filter(policy_name %in% applied$policies)
      }
    }

    tabs
  })

  # Reference points and unit conversion...
  cod_acl <- function() {
    cod_acl <- 150
    return(cod_acl)
  }

  # Reference points and unit conversion, written as zero-argument functions so
  # they read the same way as the reactives above. cod_acl and had_acl are the
  # recreational annual catch limits in metric tons; results arrive in pounds.
  cod_acl <- function(){
    cod_acl = 150
    return(cod_acl)
  }

  had_acl <- function(){
    had_acl = 515
    return(had_acl)
  }

  lb_to_mt <- function(){
    lb_to_mt = 0.000454
    return(lb_to_mt)
  }

  #' @title Sanitize the user-supplied run name
  #' @description Replaces underscores with hyphens, because "_" is the
  #'   delimiter used when result and regulation file names are split apart.
  #'   Note the saved_regs file name below is built from the raw input$Run_Name,
  #'   not from this sanitized version.
  #' @return The run name as a single string.
  Run_Name <- function(){
    if(stringr::str_detect(input$Run_Name, "_")){
      Run_Name <-  gsub("_", "-", input$Run_Name)
    }else {
      Run_Name <- input$Run_Name
    }
    print(Run_Name)
    return(Run_Name)
  }

  #' @title Normalize a policy name for matching
  #' @description The same run can be spelled "KB_test" in the output files'
  #'   policy_name column and "KB-test" in saved_regs (Run_Name() swaps "_" for
  #'   "-"). This builds a join key that treats hyphens and underscores as the
  #'   same character and ignores stray whitespace, so the two sides match.
  #'   It is used only for joining; the names shown to users are unchanged.
  #' @param x Character vector of policy names.
  #' @return Character vector of normalized keys.
  policy_key <- function(x){
    gsub("[-_]", "-", trimws(as.character(x)))
  }

  #' @title Read every regulation set ever submitted
  #' @description Stacks all saved_regs/*.csv into one long table. Each row is
  #'   one regulation element (e.g. "codFH_1_bag") for one run.
  #' @return A tibble with columns run_name, input, value.
  regs<- function(){
    flist <- list.files(path = here::here("saved_regs/"), pattern = "\\.csv$", full.names = TRUE)

    regs_data <- flist %>%
      purrr::map_dfr(readr::read_csv)
    return(regs_data)
  }

  padded_range <- function(values, reference = NULL, fraction = 0.05) {
    r <- range(c(values, reference), finite = TRUE)
    span <- diff(r)
    if (span == 0) span <- max(abs(r), 1)
    r + c(-1, 1) * fraction * span
  }

  set_independent_axes <- function(p, x, y, x_ref = NULL, y_ref = NULL) {
    x_range <- padded_range(x, x_ref)
    y_range <- padded_range(y, y_ref)

    p +
      ggplot2::scale_x_continuous(
        breaks = scales::breaks_width(1),       # labeled tick every $1 million
        minor_breaks = scales::breaks_width(0.5) # extra grid line every $0.5 million
      ) +
      ggplot2::scale_y_continuous(breaks = pretty(y_range)) +
      ggplot2::coord_cartesian(
        xlim = x_range,
        ylim = y_range,
        expand = FALSE
      ) +
      ggplot2::theme(
        panel.grid.minor.x = ggplot2::element_line(color = "grey90", linewidth = 0.3)
      )
  }
  ################################################################################
  ################################################################################
  # Section C: Summary table and the cod-vs-haddock mortality scatter
  ################################################################################
  ################################################################################

  output$DTout <- DT::renderDT({
    # Total recreational mortality = landed weight + dead discards, summed
    # across seasons within a draw, then converted from pounds to metric tons.
    # under_acl counts the draws in which that total stayed under the ACL; the
    # column is later labelled "%", which is only literally true when the model
    # is run with 100 draws.
    catch_agg<- outputs() %>%
      dplyr::filter(metric %in% c("tot_keep_cod_weight_lb_new", "tot_discmort_cod_weight_lb_new",
                                  "tot_keep_hadd_weight_lb_new", "tot_discmort_hadd_weight_lb_new"),
                    mode == "all modes") %>%
      dplyr::mutate(species = stringr::str_extract(metric, "cod|hadd")) %>%
      dplyr::group_by(policy_name, species, iteration) %>%
      dplyr::summarise(Value = sum(as.numeric(value))) %>%
      dplyr::mutate(Value = Value * lb_to_mt()) %>%
      dplyr::mutate(under_acl = dplyr::case_when(species == "cod" & Value <= cod_acl() ~ 1, TRUE ~ 0),
                    under_acl = dplyr::case_when(species == "hadd" & Value <= had_acl() ~ 1, TRUE ~ under_acl)) %>%
      dplyr::group_by(policy_name, species) %>%
      dplyr::summarise(under_acl = sum(under_acl),
                       Value = round(median(Value),0)) %>%
      tidyr::pivot_wider(names_from = species, values_from = c(Value, under_acl)) %>%
      dplyr::mutate(under_acl_cod = round((under_acl_cod/101)*100, digits = 1),
                    under_acl_hadd = round((under_acl_hadd/101)*100, digits = 1)) %>%
      dplyr::ungroup() %>%
      # Hyphen/underscore-insensitive key for joining to the saved regulations
      dplyr::mutate(join_key = policy_key(policy_name))

    # The saved regulations arrive as opaque name/value pairs, so species, mode,
    # season number and season endpoint (op/cl) are recovered by pattern
    # matching on the input name (e.g. "codFH_seas2_op"). The year prefix is
    # stripped from dates so seasons display as MM-DD. Any species/mode/season
    # group containing a 0 (an unused extra season) is dropped.
    regs1 <- regs() %>%
      dplyr::rename("model" = "run_name") %>%
      dplyr::mutate(
        species = stringr::str_extract(input, "^[a-z]+"),
        mode    = stringr::str_extract(input, "(FH|PR)"),
        season  = stringr::str_extract(input, "\\d+"),
        bound   = stringr::str_extract(input, "(op|cl)"),
        #  value    = stringr::str_remove(value, "^\\d{4}-")  # remove year
      ) %>%
      dplyr::group_by(model, species, mode, season) %>%
      dplyr::filter(!any(value == 0))

    seasons <- regs1 %>%
      dplyr::select(!input) %>%
      dplyr::filter(bound %in% c("op", "cl")) %>%
      dplyr::mutate(
        value = lubridate::ymd(value),
        value = trimws(format(value, "%b %e"))
      ) %>%
      tidyr::pivot_wider(names_from = bound,values_from = value) %>%
      dplyr::mutate(season_range = paste(op, "-", cl)) %>%
      dplyr::group_by(model, species, mode) %>%
      dplyr::summarise(season = paste(season_range, collapse = ",<br>"),.groups = "drop") %>%
      tidyr::pivot_wider(names_from = species, values_from = season, names_glue = "{species}season")

    bags <- regs1 %>%
      dplyr::filter(stringr::str_detect(input, "bag")) %>%
      dplyr::mutate(bag_type = paste0(species, "bag")) %>%
      dplyr::group_by(model, mode, bag_type) %>%
      dplyr::summarise(bag = dplyr::first(value), .groups = "drop") %>%
      tidyr::pivot_wider(names_from = bag_type,values_from = bag)

    minsizes <- regs1 %>%
      dplyr::filter(stringr::str_detect(input, "len")) %>%
      dplyr::mutate(size_type = paste0(species, "len")) %>%
      dplyr::group_by(model, mode, size_type) %>%
      dplyr::summarise(size = dplyr::first(value), .groups = "drop") %>%
      tidyr::pivot_wider(names_from = size_type,values_from = size)

    final_table <- seasons %>%
      dplyr::left_join(bags, by = c("model", "mode")) %>%
      dplyr::left_join(minsizes, by = c("model", "mode")) %>%
      dplyr::mutate(join_key = policy_key(model)) %>%
      dplyr::left_join(catch_agg, by = "join_key") %>%
      dplyr::select(model, mode, codseason, codbag, codlen, hadseason, hadbag, hadlen, Value_cod, Value_hadd, under_acl_cod, under_acl_hadd) %>%
      dplyr::rename(Mode = mode,
                    `Policy Identifier` = model,
                    `Cod Bag Limit` = codbag,
                    `Cod Minimum Size (in)` = codlen,
                    `Cod Season(s)` = codseason,
                    `Haddock Bag Limit` = hadbag,
                    `Haddock Minimum Size (in)` = hadlen,
                    `Haddock Season(s)` = hadseason,
                    `% under Cod ACL` = under_acl_cod,
                    `% under Haddock ACL` = under_acl_hadd,
                    `Cod Total Mortality` = Value_cod,
                    `Haddock Total Mortality` = Value_hadd)

    DT::datatable(
      final_table,
      escape = FALSE,
      rownames = FALSE,
      caption = htmltools::tags$caption(
        htmltools::tags$div(
          "Regulations and projected outcomes",
          style = "font-size: 18px; font-weight: bold; color: #000000;"
        ),
        htmltools::tags$div(
          "Green shaded rows indicate policy alternatives that meet the sub-ACL for both species.",
          style = "font-size: 14px; font-weight: normal; color: #000000; margin-top: 4px;"
        ),
        htmltools::tags$div(style = "height: 14px;"),
        style = "caption-side: top; text-align: left;"
      ),,
      container = htmltools::withTags(
        table(
          class = "display compact",
          thead(
            tr(
              th(rowspan = 2, "Policy identifier"),
              th(rowspan = 2, "Mode"),
              th(colspan = 3, "Cod regulations"),
              th(colspan = 3, "Haddock regulations"),
              th(colspan = 4, "Projected outcomes")
            ),
            tr(
              th("Season(s)"), th("Bag limit"), th("Min. size (in.)"),
              th("Season(s)"), th("Bag limit"), th("Min. size (in.)"),
              th("Cod rec. mortality (mt)"), th("Hadd. rec. mortality (mt)"),
              th("% under cod ACL"), th("% under hadd. ACL")
            )
          )
        )
      ),
      options = list(
        scrollX = TRUE,
        scrollY = "450px",
        scrollCollapse = TRUE,
        paging = FALSE,
        autoWidth = FALSE,
        columnDefs = list(
          list(className = "dt-center", targets = c(1, 3, 4, 6, 7, 8:11)),
          list(width = "110px", targets = 0),  # Policy Identifier
          list(width = "65px", targets = 1),   # Mode
          list(width = "110px", targets = c(2, 5)),
          list(width = "55px", targets = c(3, 6)),
          list(width = "65px", targets = c(4, 7)),
          list(width = "115px", targets = 8:11)
        ),
        rowCallback = DT::JS(
          "function(row, data) {
     var cod = parseFloat(data[10]);
     var hadd = parseFloat(data[11]);
     var color = (cod > 50 && hadd > 50) ? '#E2F0D9' : '';
     $('td', row).css('background-color', color);
   }"
        )

      )
    )
  })


  zero_line_color <- "grey75"
  arrow_yshift <- -60
  common_margin <- list(l = 110, r = 130, t = 75, b = 130, autoexpand = FALSE)

  output$totCatch <- plotly::renderPlotly({

    catch_agg<- plot_tables()$mort %>%
      dplyr::mutate(under_acl = dplyr::case_when(species == "cod" & Value <= cod_acl() ~ 1, TRUE ~ 0),
                    under_acl = dplyr::case_when(species == "hadd" & Value <= had_acl() ~ 1, TRUE ~ under_acl)) %>%
      dplyr::group_by(policy_name, species) %>%
      dplyr::summarise(under_acl = (100/length(unique(iteration)))*sum(under_acl),
                       Value = round(median(Value),0))  %>%
      tidyr::pivot_wider(names_from = species, values_from = c(Value, under_acl)) %>%
      dplyr::rename(`Cod Mortality`=Value_cod) %>%
      dplyr::rename(`Haddock Mortality`=Value_hadd) %>%
      dplyr::ungroup()


    x_range <- range(c(catch_agg$`Cod Mortality`, cod_acl()), finite = TRUE)
    y_range <- range(c(catch_agg$`Haddock Mortality`, had_acl()), finite = TRUE)

    x_pad <- 0.05 * diff(x_range)
    y_pad <- 0.05 * diff(y_range)

    x_range <- x_range + c(-x_pad, x_pad)
    y_range <- y_range + c(-y_pad, y_pad)

    show_all_policies <- isTRUE(applied$all)

    p<- catch_agg %>%
      ggplot2::ggplot(ggplot2::aes(x = `Cod Mortality`, y = `Haddock Mortality`))+
      ggplot2::geom_point(ggplot2::aes(#colour = under_acl_cod2, size = under_acl_had2,
        text = paste0("Policy: ", policy_name,
                      "<br>Cod mortality (mt): ", `Cod Mortality`,
                      "<br>Haddock mortality (mt): ", `Haddock Mortality`,
                      "<br>% under cod ACL: ", round(under_acl_cod, 1),
                      "<br>% under haddock ACL: ", round(under_acl_hadd, 1))), size=1.5, color="#003087") +
      ggplot2::geom_text(
        ggplot2::aes(label = point_label(policy_name)),
        nudge_y = 1.5,
        size = 3,
        na.rm = TRUE
      ) +
      ggplot2::labs(colour="% of simulations under cod ACL",
                    size="% of simulations under haddock ACL")+
      #ggplot2::geom_text(ggplot2::aes(label = policy_name), check_overlap = TRUE)+
      ggplot2::geom_vline( xintercept =cod_acl(), linetype="dashed")+
      ggplot2::geom_hline( yintercept =had_acl(), linetype="dashed")+
      ggplot2::guides(size = "none")+
      ggplot2::xlab(NULL) +
      ggplot2::ylab(NULL) +
      ggplot2::scale_x_continuous(breaks = pretty(x_range)) +
      ggplot2::scale_y_continuous(breaks = pretty(y_range)) +
      ggplot2::coord_cartesian(xlim = x_range, ylim = y_range, expand = FALSE)



    fig <- plotly::ggplotly(p, tooltip = "text") %>%
      plotly::style(textposition = "top center") %>%
      plotly::layout(
        title = list(
          text = "<b>Projected cod and haddock recreational mortality</b>",
          x = .10,
          xanchor = "left",
          y = 0.94,
          yanchor = "top",
          font = list(size = 18)
        ),
        xaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        yaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        margin = common_margin,
        yaxis = list(title = list(text = "")),

        width = 1100,
        height = 650,
        autosize = FALSE,
        annotations = list(
          list(
            x = 1,
            y = had_acl(),
            text = "Haddock ACL",
            font = list(size = 12),
            xref = "paper",
            yref = "y",
            xanchor = "left",
            yanchor = "middle",
            showarrow = FALSE#,
            #xshift = 5
          ),
          list(
            x = cod_acl(),
            y = 1,
            text = "Cod ACL",
            font = list(size = 12),
            xref = "x",
            yref = "paper",
            xanchor = "center",
            yanchor = "top",
            showarrow = FALSE,
            yshift = 20
          ),
          list(
            x = .5,
            y = 0,
            xref = "paper",
            yref = "paper",
            text = "Cod mortality (mt)",
            xanchor = "center",
            yanchor = "middle",
            yshift = -40,
            showarrow = FALSE,
            font = list(size = 16)
          ),
          list(
            x = 0,
            y = 0.5,
            xref = "paper",
            yref = "paper",
            text = "Haddock mortality (mt)",
            textangle = -90,
            xanchor = "center",
            yanchor = "middle",
            showarrow = FALSE,
            font = list(size = 16),
            xshift = -50

          )
        )
      )
    fig
  })


  ################################################################################
  ################################################################################
  # Section D: Supplemental figures (shown only when the user ticks the box)
  ################################################################################
  ################################################################################

  # The blocks below follow one template: guard on the checkbox group, then
  # render a figure of a performance measure. The per-iteration sums they start
  # from are built once in iter_tables(); a change to how mortality, harvest,
  # CV or trips are summed across seasons is made there, not in each figure.


  # CV is compensating variation: dollars per choice occasion associated
  # in change in trip outcomes from baseline summed over
  # the year, i.e. how much better or worse off anglers are under this
  # policy. The figures use the level, CV.
  output$addCVCod <- renderUI({
    if (any("CV" == input$fig)) {
      shiny::div(
        style = "margin-bottom: 50px;",
        plotly::plotlyOutput("cvCodPlot", width = "1100px", height = "650px")
      )
    }
  })

  output$cvCodPlot <- plotly::renderPlotly({
    req(any("CV" == input$fig))


    welfare <- plot_tables()$cv

    catch<- plot_tables()$mort %>%
      dplyr::mutate(Value = round(Value, 0)) %>%
      tidyr::pivot_wider(names_from = species, values_from = Value) %>%
      dplyr::left_join(welfare, by = c("policy_name", "iteration")) %>%
      dplyr::group_by(policy_name) %>%
      dplyr::summarise(`CV($M)` = median(CV)/1000000,
                       cod = median(cod),
                       hadd = median(hadd))

    p1<- catch %>% ggplot2::ggplot(ggplot2::aes(x = `CV($M)`, y = cod))+
      ggplot2::geom_point(
        ggplot2::aes(text = paste0("Policy: ", policy_name,
                                   "<br>CV ($M): ", round(`CV($M)`, 2),
                                   "<br>Cod mortality (mt): ", cod)), size=1.5, color="#003087") +
      ggplot2::geom_text(
        ggplot2::aes(label = point_label(policy_name)),
        nudge_y = .5,
        size = 3,
        na.rm = TRUE
      ) +
      ggplot2::geom_hline( yintercept =cod_acl(), linetype="dashed")+
      ggplot2::geom_vline( xintercept =0,color=zero_line_color, linetype="dotted") +
      #ggplot2::geom_text(ggplot2::aes(label = policy_name), check_overlap = TRUE)+
      ggplot2::xlab(NULL) +
      ggplot2::ylab(NULL) +
      ggplot2::theme(legend.position = "none")

    p1 <- set_independent_axes(
      p1,
      x = catch$`CV($M)`,
      y = catch$cod,
      x_ref = 0,
      y_ref = cod_acl()
    )

    fig1<- plotly::ggplotly(p1, tooltip = "text") %>%
      plotly::style(textposition = "top center")

    # --- decide which arrow to show ---
    cv_vals    <- catch$`CV($M)`
    n_neg      <- sum(cv_vals < 0, na.rm = TRUE)
    n_pos      <- sum(cv_vals > 0, na.rm = TRUE)
    show_gains <- n_neg >= n_pos   # ties go to "gains"

    if (show_gains) {
      arrow_end  <- min(cv_vals, na.rm = TRUE)   # leftmost point
      arrow_text <- "More favorable economic outcomes for anglers"
      label_anchor <- "left"
    } else {
      arrow_end  <- max(cv_vals, na.rm = TRUE)   # rightmost point
      arrow_text <- "Less favorable economic outcomes for anglers"
      label_anchor <- "right"
    }

    zero_line_color <- "#BFBFBF"

    arrow_x_range <- padded_range(catch$`CV($M)`, reference = 0)
    arrow_px_length <- abs(arrow_end) / diff(arrow_x_range) * 820  # approx. plot width
    dot_spacing_px <- 6
    n_positions <- max(3L, ceiling(arrow_px_length / dot_spacing_px) + 1L)

    dot_x <- seq(0, arrow_end, length.out = n_positions)

    arrow_dots <- lapply(dot_x[-c(1, n_positions)], function(x_dot) {
      list(
        x = x_dot,
        y = 0,
        xref = "x",
        yref = "paper",
        xanchor = "center",
        yanchor = "middle",
        yshift = arrow_yshift+2,
        showarrow = FALSE,
        text = "·",
        font = list(color = zero_line_color, size = 18)
      )
    })


    subtitle_ann <- list(
      x = 0,
      y = 1,
      yshift = 15,
      xref = "paper",
      yref = "paper",
      text = paste0(
        "Negative compensating variation (CV) indicates aggregate economic <i>gains</i> to anglers relative<br>",
        "to the November 2025 through October 2026 period; positive values indicate economic <i>losses</i>."
      ),
      xanchor = "left",
      yanchor = "bottom",
      align = "left",
      showarrow = FALSE,
      font = list(size = 14)
    )

    arrowhead_ann <- list(
      x = arrow_end,
      y = 0,
      ax = ifelse(arrow_end < 0, 5, -5),
      ay = 0,
      xref = "x",
      yref = "paper",
      axref = "pixel",
      ayref = "pixel",
      yshift = arrow_yshift,
      showarrow = TRUE,
      arrowhead = 2,
      arrowsize = 1,
      arrowwidth = 2,
      arrowcolor = zero_line_color,
      text = ""
    )
    outcome_label_ann <- list(
      x = arrow_end,
      y = 0,
      xref = "x",
      yref = "paper",
      xanchor = label_anchor,
      yanchor = "top",
      yshift = arrow_yshift - 7,
      showarrow = FALSE,
      text = arrow_text,
      font = list(size = 12)
    )

    acl_ann <- list(
      x = 1,
      y = cod_acl(),
      text = "Cod ACL",
      xref = "paper",
      yref = "y",
      xanchor = "left",
      yanchor = "middle",
      showarrow = FALSE,
      xshift = 0,
      font=list(size = 12)
    )

    xlab_ann<-list(
      x = .5,
      y = 0,
      xref = "paper",
      yref = "paper",
      text = "Compensating variation ($ millions)",
      xanchor = "center",
      yanchor = "middle",
      yshift = -40,
      showarrow = FALSE,
      font = list(size = 16))

    ylab_ann<-list(
      x = 0,
      y = 0.5,
      xref = "paper",
      yref = "paper",
      text = "Cod mortality (mt)",
      textangle = -90,
      xanchor = "center",
      yanchor = "middle",
      showarrow = FALSE,
      font = list(size = 16),
      xshift = -50)


    annotations_all <- c(
      list(subtitle_ann),
      arrow_dots,
      list(arrowhead_ann, outcome_label_ann, acl_ann, xlab_ann, ylab_ann)


    )

    fig1 <- fig1 %>%
      plotly::layout(
        xaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        yaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        width = 1100,
        height = 650,
        autosize = FALSE,
        margin = common_margin,
        title = list(
          text = "<b>Projected cod recreational mortality and economic effects on anglers</b>",
          x = .10,
          y=.99,
          xanchor = "left",
          font = list(size = 18)
        ),
        annotations = annotations_all
      )
    fig1
  })



  # Haddock recf mortality and CV
  output$addCVHad <- renderUI({
    if(any("CV" == input$fig)){

      shiny::div(
        style = "margin-bottom: 50px;",
        plotly::plotlyOutput("cvHadPlot", width = "1100px", height = "650px")
      )
    }
  })



  output$cvHadPlot <- plotly::renderPlotly({
    req(any("CV" == input$fig))


    welfare <- plot_tables()$cv

    catch<- plot_tables()$mort %>%
      dplyr::mutate(Value = round(Value, 0)) %>%
      tidyr::pivot_wider(names_from = species, values_from = Value) %>%
      dplyr::left_join(welfare, by = c("policy_name", "iteration")) %>%
      dplyr::group_by(policy_name) %>%
      dplyr::summarise(`CV($M)` = median(CV)/1000000,
                       cod = median(cod),
                       hadd = median(hadd))

    p2<- catch %>% ggplot2::ggplot(ggplot2::aes(x = `CV($M)`, y = hadd))+
      ggplot2::geom_point(
        ggplot2::aes(text = paste0("Policy: ", policy_name,
                                   "<br>CV ($M): ", round(`CV($M)`, 2),
                                   "<br>Haddock mortality (mt): ", hadd)), size=1.5, color="#003087") +
      ggplot2::geom_text(
        ggplot2::aes(label = point_label(policy_name)),
        nudge_y = .5,
        size = 3,
        na.rm = TRUE
      ) +
      ggplot2::geom_hline( yintercept =had_acl(), linetype="dashed")+
      ggplot2::geom_vline( xintercept =0,color=zero_line_color, linetype="dotted") +
      #ggplot2::geom_text(ggplot2::aes(label = policy_name), check_overlap = TRUE)+
      ggplot2::xlab(NULL) +
      ggplot2::ylab(NULL) +
      ggplot2::theme(legend.position = "none")

    p2 <- set_independent_axes(
      p2,
      x = catch$`CV($M)`,
      y = catch$hadd,
      x_ref = 0,
      y_ref = had_acl()
    )

    fig2<- plotly::ggplotly(p2, tooltip = "text") %>%
      plotly::style(textposition = "top center")

    # --- decide which arrow to show ---
    cv_vals    <- catch$`CV($M)`
    n_neg      <- sum(cv_vals < 0, na.rm = TRUE)
    n_pos      <- sum(cv_vals > 0, na.rm = TRUE)
    show_gains <- n_neg >= n_pos   # ties go to "gains"

    if (show_gains) {
      arrow_end  <- min(cv_vals, na.rm = TRUE)   # leftmost point
      arrow_text <- "More favorable economic outcomes for anglers"
      label_anchor <- "left"
    } else {
      arrow_end  <- max(cv_vals, na.rm = TRUE)   # rightmost point
      arrow_text <- "Less favorable economic outcomes for anglers"
      label_anchor <- "right"
    }

    zero_line_color <- "#BFBFBF"

    arrow_x_range <- padded_range(catch$`CV($M)`, reference = 0)
    arrow_px_length <- abs(arrow_end) / diff(arrow_x_range) * 820  # approx. plot width
    dot_spacing_px <- 6
    n_positions <- max(3L, ceiling(arrow_px_length / dot_spacing_px) + 1L)

    dot_x <- seq(0, arrow_end, length.out = n_positions)

    arrow_dots <- lapply(dot_x[-c(1, n_positions)], function(x_dot) {
      list(
        x = x_dot,
        y = 0,
        xref = "x",
        yref = "paper",
        xanchor = "center",
        yanchor = "middle",
        yshift = arrow_yshift+2,
        showarrow = FALSE,
        text = "·",
        font = list(color = zero_line_color, size = 18)
      )
    })


    subtitle_ann <- list(
      x = 0,
      y = 1,
      yshift = 15,
      xref = "paper",
      yref = "paper",
      text = paste0(
        "Negative compensating variation (CV) indicates aggregate economic <i>gains</i> to anglers relative<br>",
        "to the November 2025 through October 2026 period; positive values indicate economic <i>losses</i>."
      ),
      xanchor = "left",
      yanchor = "bottom",
      align = "left",
      showarrow = FALSE,
      font = list(size = 14)
    )

    arrowhead_ann <- list(
      x = arrow_end,
      y = 0,
      ax = ifelse(arrow_end < 0, 5, -5),
      ay = 0,
      xref = "x",
      yref = "paper",
      axref = "pixel",
      ayref = "pixel",
      yshift = arrow_yshift,
      showarrow = TRUE,
      arrowhead = 2,
      arrowsize = 1,
      arrowwidth = 2,
      arrowcolor = zero_line_color,
      text = ""
    )
    outcome_label_ann <- list(
      x = arrow_end,
      y = 0,
      xref = "x",
      yref = "paper",
      xanchor = label_anchor,
      yanchor = "top",
      yshift = arrow_yshift - 7,
      showarrow = FALSE,
      text = arrow_text,
      font = list(size = 12)
    )

    acl_ann <- list(
      x = 1,
      y = had_acl(),
      text = "Haddock ACL",
      xref = "paper",
      yref = "y",
      xanchor = "left",
      yanchor = "middle",
      showarrow = FALSE,
      xshift = 0,
      font=list(size = 12)
    )

    xlab_ann<-list(
      x = .5,
      y = 0,
      xref = "paper",
      yref = "paper",
      text = "Compensating variation ($ millions)",
      xanchor = "center",
      yanchor = "middle",
      yshift = -40,
      showarrow = FALSE,
      font = list(size = 16))

    ylab_ann<-list(
      x = 0,
      y = 0.5,
      xref = "paper",
      yref = "paper",
      text = "Haddock mortality (mt)",
      textangle = -90,
      xanchor = "center",
      yanchor = "middle",
      showarrow = FALSE,
      font = list(size = 16),
      xshift = -50)


    annotations_all <- c(
      list(subtitle_ann),
      arrow_dots,
      list(arrowhead_ann, outcome_label_ann, acl_ann, xlab_ann, ylab_ann)


    )

    fig2 <- fig2 %>%
      plotly::layout(
        xaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        yaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        width = 1100,
        height = 650,
        autosize = FALSE,
        margin = common_margin,
        title = list(
          text = "<b>Projected haddock recreational mortality and economic effects on anglers</b>",
          x = .10,
          y=.99,
          xanchor = "left",
          font = list(size = 18)
        ),
        annotations = annotations_all
      )
    fig2
  })



  # harvest to total mortality ratio
  div(plotly::plotlyOutput("harvmortPlot", width = "1100px", height = "650px"))

  output$addHarvMort <- renderUI({
    if(any("Harvest" == input$fig)){

      div(style = "margin-bottom: 50px;",
          plotly::plotlyOutput("harvmortPlot", width = "1100px", height = "650px"))
    }
  })

  output$harvmortPlot <- plotly::renderPlotly({
    req(any("Harvest" == input$fig))
    harvmort <- plot_tables()$harv

    catch<- plot_tables()$mort %>%
      dplyr::mutate(tot_mort = round(Value, 0)) %>%
      dplyr::select(policy_name, iteration, species, tot_mort) %>%
      dplyr::left_join(harvmort, by = c("policy_name", "iteration", "species")) %>%
      dplyr::mutate(harvmort_ratio = harv_mort/tot_mort) %>%
      dplyr::select(policy_name, mode, species, iteration, harvmort_ratio) %>%
      tidyr::pivot_wider(names_from = species, values_from = c(harvmort_ratio)) %>%
      dplyr::group_by(policy_name) %>%
      dplyr::summarise(`Cod harvest mortality ratio` = median(cod),
                       `Haddock harvest mortality ratio` = median(hadd)) %>%
      dplyr::ungroup()

    p3 <- catch %>%
      ggplot2::ggplot(ggplot2::aes(
        x = `Cod harvest mortality ratio`,
        y = `Haddock harvest mortality ratio`
      )) +
      ggplot2::geom_point(
        ggplot2::aes(text = paste0(
          "Policy: ", policy_name,
          "<br>Cod harvest mortality ratio: ",
          round(`Cod harvest mortality ratio`, 2),
          "<br>Haddock harvest mortality ratio: ",
          round(`Haddock harvest mortality ratio`, 2)
        )),
        size = 1.5,
        color = "#003087"
      ) +
      ggplot2::geom_text(
        ggplot2::aes(label = point_label(policy_name)),
        nudge_y = .02,
        size = 3,
        na.rm = TRUE
      ) +
      ggplot2::xlab(NULL) +
      ggplot2::ylab(NULL) +
      ggplot2::scale_x_continuous(breaks = seq(0, 1, by = 0.1)) +
      ggplot2::scale_y_continuous(breaks = seq(0, 1, by = 0.1)) +
      ggplot2::coord_cartesian(xlim = c(0, 1), ylim = c(0, 1), expand = FALSE) +
      ggplot2::theme(legend.position = "none")

    fig3 <- plotly::ggplotly(p3, tooltip = "text") %>%
      plotly::style(textposition = "top center") %>%
      plotly::layout(
        width = 1100,
        height = 650,
        autosize = FALSE,
        margin = common_margin,
        title = list(
          text = "<b>Projected cod and haddock harvest-to-total mortality ratio</b>",
          xanchor = "left",
          x = .10,
          y=.99,

          yanchor = "top",
          font = list(size = 18)
        ),
        xaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        yaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        annotations = list(
          list(
            x = 0,
            y = 1,
            yshift = 30,
            xref = "paper",
            yref = "paper",
            text = "Ratio is harvest weight divided by total mortality weight (harvest + dead discards).",
            xanchor = "left",
            yanchor = "bottom",
            showarrow = FALSE,
            font = list(size = 14)
          ),
          list(
            x = 0,
            y = 1,
            yshift = 10,
            xref = "paper",
            yref = "paper",
            text = "A higher harvest-to-total mortality means that more of total projected rec. removals come from harvested fish.",
            xanchor = "left",
            yanchor = "bottom",
            showarrow = FALSE,
            font = list(size = 14)
          ),
          list(
            x = 0.5,
            y = 0,
            xref = "paper",
            yref = "paper",
            text = "Cod harvest ratio",
            xanchor = "center",
            yanchor = "middle",
            yshift = -40,
            showarrow = FALSE,
            font = list(size = 16)
          ),
          list(
            x = 0,
            y = 0.5,
            xref = "paper",
            yref = "paper",
            text = "Haddock harvest ratio",
            textangle = -90,
            xanchor = "center",
            yanchor = "middle",
            xshift = -50,
            showarrow = FALSE,
            font = list(size = 16)
          )
        )
      )

    fig3

  })

  output$addTrips <- renderUI({
    if (any("Trips" == input$fig)) {
      shiny::div(
        style = "margin-bottom: 50px;",
        plotly::plotlyOutput("tripsPlot", width = "1100px", height = "650px")
      )
    }
  })


  output$tripsPlot <- plotly::renderPlotly({
    req(any("Trips" == input$fig))

    trips_draws <- plot_tables()$trips

    trip_summary <- trips_draws %>%
      dplyr::group_by(policy_name) %>%
      dplyr::summarise(
        median_trips = median(trips, na.rm = TRUE),
        lower = stats::quantile(trips, 0.025, na.rm = TRUE),
        upper = stats::quantile(trips, 0.975, na.rm = TRUE),
        .groups = "drop"
      ) %>%
      dplyr::arrange(median_trips) %>%
      dplyr::mutate(policy_name = factor(policy_name, levels = policy_name))

    p_trips <- ggplot2::ggplot(
      trip_summary,
      ggplot2::aes(x = median_trips, y = policy_name)
    ) +
      ggplot2::geom_segment(
        ggplot2::aes(x = lower, xend = upper, y = policy_name, yend = policy_name),
        color = "grey65",
        linewidth = 0.8
      ) +
      ggplot2::geom_point(
        ggplot2::aes(text = paste0(
          "Policy: ", policy_name,
          "<br>Median trips: ", format(round(median_trips), big.mark = ","),
          "<br>2.5th percentile: ", format(round(lower), big.mark = ","),
          "<br>97.5th percentile: ", format(round(upper), big.mark = ",")
        )),
        size = 1.5,
        color = "#003087"
      ) +
      ggplot2::scale_x_continuous(labels = scales::label_comma()) +
      ggplot2::labs(x = NULL, y = NULL) +
      ggplot2::theme(legend.position = "none")

    trip_subtitle <- list(
      x = 0,
      y = 1,
      yshift = 10,
      xref = "paper",
      yref = "paper",
      text = "Points show medians; lines show the 2.5th–97.5th percentile range across iterations.",
      xanchor = "left",
      yanchor = "bottom",
      showarrow = FALSE,
      font = list(size = 14)
    )


    trip_xlab <- list(
      x = 0.5,
      y = 0,
      xref = "paper",
      yref = "paper",
      text = "Number of fishing trips",
      xanchor = "center",
      yanchor = "middle",
      yshift = -40,
      showarrow = FALSE,
      font = list(size = 16)
    )

    plotly::ggplotly(p_trips, tooltip = "text") %>%
      plotly::layout(
        width = 1230,
        height = 650,
        autosize = FALSE,
        margin = list(l = 90, r = 260, t = 75, b = 130, autoexpand = FALSE),
        title = list(
          text = "<b>Projected directed cod/haddock trips by policy</b>",
          x = 0.075,
          xanchor = "left",
          y = 0.96,
          yanchor = "top",
          font = list(size = 18)
        ),
        xaxis = list(
          title = list(standoff = 5),
          tickmode = "auto",
          nticks = 10,
          showgrid = TRUE,
          minor = list(
            tickmode = "auto",
            nticks = 5,
            showgrid = TRUE
          )
        ),
        yaxis = list(
          title = list(text = ""),
          automargin = TRUE,
          side = "right"
        ),
        annotations = list(trip_subtitle, trip_xlab)
      )
  })



  ################################################################################
  ################################################################################
  # Section E: Regulation submission
  ################################################################################
  ################################################################################

  shinyjs::onclick("CODaddSeason",
                   shinyjs::toggle(id = "CodSeason2", anim = TRUE))
  shinyjs::onclick("HADaddSeason",
                   shinyjs::toggle(id = "HadSeason3", anim = TRUE))

  # Fires once per click of "Run Me": flattens the form into a long
  # name/value table, writes it to saved_regs/, and puts a message on the
  # queue that the model worker polls.
  regulations <- observeEvent(input$runmeplease,{
    library(httr)
    library(jsonlite)
    library(openssl)
    library(uuid)

    queue_url <- Sys.getenv("GROUNDFISH_AZURE_STORAGE_QUEUE_URL",unset = NA_character_)
    message("Queue URL set: ", !is.na(queue_url) && nzchar(queue_url))
    message("Queue URL length: ", ifelse(is.na(queue_url), 0, nchar(queue_url)))

    #' @title Put a run request on the Azure Storage queue
    #' @description Posts a small JSON payload naming the run. Authentication
    #'   comes entirely from the shared-access-signature token embedded in the
    #'   URL, so no credentials are handled here. Azure requires the message to
    #'   be base64-encoded inside a <QueueMessage> XML envelope.
    #' @param run_name The run identifier the worker should look for in
    #'   saved_regs/.
    #' @param queue_url_sas Full SAS URL of the queue; read from the
    #'   GROUNDFISH_AZURE_STORAGE_QUEUE_URL environment variable by default.
    #' @return TRUE invisibly; raises an error on a non-success HTTP status.
    enqueue_simple_sas <- function(run_name, queue_url_sas = Sys.getenv("GROUNDFISH_AZURE_STORAGE_QUEUE_URL")) {
      stopifnot(nzchar(run_name), nzchar(queue_url_sas))

      # Clean and ensure /messages endpoint
      queue_url_sas <- trimws(queue_url_sas, whitespace = "\" ")
      message(queue_url_sas)
      post_url <- queue_url_sas
      # post_url <- if (grepl("/messages/?$", queue_url_sas)) {
      # queue_url_sas
      # } else {
      #  paste0(sub("/$", "", queue_url_sas), "/messages")
      # }

      message(post_url)

      payload <- list(
        runName = run_name,
        submissionId = UUIDgenerate(),
        submittedAt = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
      )
      msg_b64 <- base64_encode(charToRaw(toJSON(payload, auto_unbox = TRUE)))
      xml_body <- sprintf("<QueueMessage><MessageText>%s</MessageText></QueueMessage>", msg_b64)

      res <- POST(
        url = post_url,
        body = xml_body,
        content_type_xml()
      )
      stop_for_status(res)
      invisible(TRUE)
    }

    print(Sys.getenv("GROUNDFISH_AZURE_STORAGE_QUEUE_URL"))

    regulations <- NULL
    # The naming convention in `input` is what downstream code parses:
    # <species><mode>_seas<n>_<op|cl> for season endpoints, and
    # <species><mode>_<n>_<bag|len> for bag limits and minimum sizes.

    codregs <- data.frame(run_name = c(Run_Name()),
                          input =  c("codFH_seas1_op", "codFH_seas1_cl", "codPR_seas1_op", "codPR_seas1_cl",
                                     "codFH_seas2_op", "codFH_seas2_cl", "codPR_seas2_op", "codPR_seas2_cl",

                                     "codFH_1_bag", "codPR_1_bag", "codFH_2_bag" , "codPR_2_bag",

                                     "codFH_1_len", "codPR_1_len", "codFH_2_len", "codPR_2_len"),
                          value =  c(as.character(input$CodFH_seas1[1]), as.character(input$CodFH_seas1[2]),
                                     as.character(input$CodPR_seas1[1]), as.character(input$CodPR_seas1[2]),
                                     as.character(input$CodFH_seas2[1]), as.character(input$CodFH_seas2[2]),
                                     as.character(input$CodPR_seas2[1]), as.character(input$CodPR_seas2[2]),

                                     as.character(input$CodFH_1_bag), as.character(input$CodPR_1_bag),
                                     as.character(input$CodFH_2_bag), as.character(input$CodPR_2_bag),

                                     as.character(input$CodFH_1_len), as.character(input$CodPR_1_len),
                                     as.character(input$CodFH_2_len), as.character(input$CodPR_2_len)))


    hadregs <- data.frame(run_name = c(Run_Name()),
                          input =  c("hadFH_seas1_op", "hadFH_seas1_cl", "hadPR_seas1_op", "hadPR_seas1_cl",
                                     "hadFH_seas2_op", "hadFH_seas2_cl", "hadPR_seas2_op", "hadPR_seas2_cl",
                                     "hadFH_seas3_op", "hadFH_seas3_cl", "hadPR_seas3_op", "hadPR_seas3_cl",

                                     "hadFH_1_bag", "hadPR_1_bag", "hadFH_2_bag" , "hadPR_2_bag", "hadFH_3_bag", "hadPR_3_bag",

                                     "hadFH_1_len", "hadPR_1_len", "hadFH_2_len", "hadPR_2_len",  "hadFH_3_len", "hadPR_3_len"),


                          value =  c(as.character(input$HadFH_seas1[1]), as.character(input$HadFH_seas1[2]),
                                     as.character(input$HadPR_seas1[1]), as.character(input$HadPR_seas1[2]),
                                     as.character(input$HadFH_seas2[1]), as.character(input$HadFH_seas2[2]),
                                     as.character(input$HadPR_seas2[1]), as.character(input$HadPR_seas2[2]),
                                     as.character(input$HadFH_seas3[1]), as.character(input$HadFH_seas3[2]),
                                     as.character(input$HadPR_seas3[1]), as.character(input$HadPR_seas3[2]),

                                     as.character(input$HadFH_1_bag), as.character(input$HadPR_1_bag),
                                     as.character(input$HadFH_2_bag), as.character(input$HadPR_2_bag),
                                     as.character(input$HadFH_3_bag), as.character(input$HadPR_3_bag),

                                     as.character(input$HadFH_1_len), as.character(input$HadPR_1_len),
                                     as.character(input$HadFH_2_len), as.character(input$HadPR_2_len),
                                     as.character(input$HadFH_3_len), as.character(input$HadPR_3_len)))


    regulations <- regulations %>% rbind(codregs, hadregs)

    print("before regs write")
    # File name uses the raw input, while the run_name column inside the file
    # uses the underscore-sanitized Run_Name(); the two can therefore differ.
    readr::write_csv(regulations, file = here::here(paste0("saved_regs/regs_", input$Run_Name, ".csv")))

    # print("enqueue triggered")
    # enqueue_simple_sas(input$Run_Name)
    # print("enqueued")

    return(regulations)

    policy_name <- input$Run_Name

    status <- tryCatch({
      enqueue_simple_sas(policy_name)
      paste0("Policy ", policy_name, " saved - your model run has been queued. ",
             "Results will appear when processing completes. ",
             "Be sure to change the policy name before submitting again.")
    }, error = function(e) {
      message("Enqueue failed: ", conditionMessage(e))
      paste0("Policy ", policy_name, " was saved, but the model run could not be queued. ",
             "Please try again or contact the app administrator.")
    })

    output$displaymessage <- renderText(status)

  })


  # observeEvent(input$runmeplease, {
  #   output$message <- renderText(paste0("Policy ", input$Run_Name," saved - your model run has been queued. Results will appear when the processing completes. Be sure to change the policy name before submitting again."))
  # })
}
shiny::shinyApp(ui = ui, server = server)
