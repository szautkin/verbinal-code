# PSL Grammar Summary

> Syntax templates for all major constructs. This is a quick-reference card,
> not a formal EBNF (that's on the roadmap).

---

## Module Header

```
MODULE <name>
  LAYER: <tier>
  USES: <module.symbol>, ...
  EXPORTS: <symbol>, ...
  IMPLEMENTS: <InterfaceName>
```

Separator between header and body: `---`

---

## Type Definitions

```
TYPE <Name> = <definition>

RECORD <Name>:
  <field> : <Type>
  <field> : <Type>
END RECORD

ENUM <Name> = <Value1> | <Value2> | <Value3>

-- Discriminated union:
TYPE <Name> =
  | <Variant1> { <field>: <Type>, ... }
  | <Variant2> { <field>: <Type>, ... }

TABLE <Name>:
  | <key> | <col1> | <col2> |
  | val   | val    | val    |
END TABLE

CONSTANT <name> = <value>
```

---

## Functions

```
FUNCTION [async] <name>(<param>: <Type>, ...) -> <ReturnType>
  SUMMARY: <one-line description>
  REQUIRES: <precondition>
  ENSURES: <postcondition>
  THROWS: <ErrorType> WHEN <condition>
  EXAMPLES:
    <input> -> <output>

  DETAIL:
    <statements>
  END DETAIL
END FUNCTION
```

---

## Statements

```
SET <var> TO <expr>
APPEND <item> TO <list>
CALL <function>(<args>)
AWAIT <expr>
RETURN <value>

IF <condition> THEN
  <statements>
ELSE IF <condition> THEN
  <statements>
ELSE
  <statements>
END IF

MATCH <value> WITH
  | <Variant1> -> <statements>
  | <Variant2> -> <statements>
END MATCH

FOR EACH <item> IN <collection> DO
  <statements>
END FOR

WHILE <condition> DO
  <statements>
END WHILE

TRY
  <statements>
CATCH <ErrorType>
  <statements>
FINALLY
  <statements>
END TRY
```

---

## Pattern Templates

```
PATTERN <name><<TypeParam>>(<params>) -> <ReturnType>
  <body with <TypeParam> placeholders>
END PATTERN

-- Instantiation:
APPLIES <pattern> WITH <param> = <value>, ...
```

---

## Components

```
COMPONENT <Name>(Props)
  SUMMARY: <description>

  PROPS:
    <prop> : <Type>

  STATE <var> : <Type> = <default>

  CONTEXT { <var1>, <var2> } FROM <ProviderName>

  DERIVED <var> FROM [<dep1>, <dep2>]:
    <computation>
  END DERIVED

  EFFECT ON [<dep1>, <dep2>] DO:
    <side effect>
    CLEANUP:
      <teardown>
  END EFFECT

  LIFECYCLE MOUNT:
    <one-time setup>

  HANDLER <handleName>(<params>):
    <event handling logic>
  END HANDLER

  RENDER:
    <JSX-like tree>
    WHEN <condition> ->
      <conditional content>
    FOR EACH <item> IN <list> RENDER:
      <repeated content>
    SLOT <name>
END COMPONENT
```

---

## Architecture

```
INTERFACE <Name>
  FUNCTION <signature>
    SUMMARY: ...
    ENSURES: ...
END INTERFACE

FLOW <name>
  TRIGGER: <event>
  STEPS:
    1. <step>
    2. <step>
  ERROR AT <step>: <handling>
  CANCEL AT <step>: <handling>
END FLOW

INVARIANT: <system-wide truth>

ROUTE <name>
  METHOD: <GET|POST|PUT|DELETE|PATCH>
  PATH: <url pattern>
  MIDDLEWARE: [<list>]
  REQUEST_BODY: <Type>
  RESPONSE: <status> -> <Type>
  <implementation>
END ROUTE
```

---

## Backend Constructs (Phase 7)

```
SERVICE <Name>
  SCOPE: <singleton|request|transient>
  REQUIRES: <dependency>, ...
  PROVIDES: <Name>
  <functions>
END SERVICE

CONFIG <Name>
  SOURCE: <environment|configmap(...)>
  <field> : <Type> = <default>  [env: "<VAR>", required]
  INVARIANT: <validation>
END CONFIG

ENTITY <Name>
  PRIMARY KEY: <field>
  <field> : <Type>  [column: "...", nullable]
  RELATION: <one-to-many|many-to-one>(Target)
  INDEX: <fields>
END ENTITY

EXCEPTION <Name>
  HTTP_STATUS: <code>
  MESSAGE: <template>
END EXCEPTION

REPOSITORY <Name>
  ENTITY: <EntityName>
  QUERY <name>(<params>) -> <Type>:
    <query body>
END REPOSITORY

STATE MACHINE <Name>
  STATES: <State1> | <State2> | <State3>
  INITIAL: <State1>
  TRANSITION: <from> -> <to> WHEN <condition> DO <action>
END STATE MACHINE
```

---

## Annotations

```
NOTE: <contextual information>
-- <inline comment>
```
