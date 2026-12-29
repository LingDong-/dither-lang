# Dither FFI

The Dither programming language currently supports three targets: its own VM/Interpreter, and transpilation targets C and JavaScript. This is very convenient for users of Dither; However, to wrap a library for it, we need to wrap it three times. This document outlines how.

## Known limitations

These are somewhat regrettable decisions initially made out of convenience. Due to the number of libraries that already depend on it (including all the Dither standard libraries), wrapper-authors must unfortunately bear with these small nuisances until next major version of the language:

- VM and C targets have different wrapper API / data layout, so separate wrappers are needed.
- The wrapper APIs are not prefixed with namespace (e.g. `ARG_POP()` instead of `DITHER_ARG_POP()`)
- Struct layout is different from C, and is tightly packed without padding.

## Folder structure

```
mylib/
L> header.dh     // header in Dither
L> dynamic.c     // wrapper for VM / Interpreter
L> static.c      // wrapper for C target
L> static.js     // wrapper for JS target
L> cflags.txt    // compiler/linker flags for VM/C targets
```

The above files must be present, and named exactly as above. Additional files can be included as needed.

## Header in Dither

Write the namespace as you would in Dither, but for wrapped functions, simply do not supply implementation. You can also implement simple things directly in Dither if you wish, or have flags in Dither.

Minimal:

```dh
namespace mylib{
  func div(a:i32,b:i32):i32;
}
```

More things:

```dh
namespace mylib{
  typedef SomeType = {
    x:f32;
  }

  SOME_FLAG := 42;
  func add(a:i32,b:i32):i32{return a+b}

  func div(a:i32,b:i32):i32;
  func repeat(s:str,n:i32):str;
}
```

See appendix A for types in Dither and thier descriptions.

## VM / Interpreter

Template (dynamic.c):

```c
#include "path/to/dither-lang/src/interp.c"

#ifndef EXPORTED
#ifdef _WIN32
#define EXPORTED __declspec(dllexport)
#else
#define EXPORTED __attribute__ ((visibility ("default")))
#endif
#endif

EXPORTED void mylib_div(var_t* ret, gstate_t* _g){
  int32_t second = ARG_POP(_g, i32);
  int32_t first  = ARG_POP(_g, i32);
  ret->u.i32 = (first/second);
}

EXPORTED void lib_init_mylib(gstate_t* _g){
  register_cfunc(&(_g->cfuncs), "mylib.div", mylib_div);
}
```

Then compile to `dynamic.so`, example Makefile rule (macOS/Linux):

```sh
dynamic.so:
	DEADSTRIP="-fdata-sections -ffunction-sections -Wl,--gc-sections";\
	if [ "$$(uname)" == "Darwin" ]; then\
		DEADSTRIP="-dead_strip";\
	fi;\
	f=dynamic.c;\
	CFLAGS="$$CFLAGS -L. ";\
	eval "$$(cat cflags.txt)";\
	echo $(src) $$f ":" $$CFLAGS;\
	gcc -O3 $$DEADSTRIP -shared -o $${f%.*}.so -fPIC -fvisibility=hidden $$f $$CFLAGS;
```

On windows:

```bat
dynamic.dll:
	cmd /V:ON /C "cl.exe /O2 /LD dynamic.c /Fe:dynamic.dll $(MSVCFLAGS) && del dynamic.lib && del dynamic.exp"
```

The interpreter will `dlopen` the `dynamic.so` and call `lib_init_mylib` where `mylib` is the name of the library (determined by the name of the library folder). Therefore, `lib_init_mylib` must exist, and in it all the functions must be registered with `register_cfunc`, as shown in the template.

Though it is possible to implement everything inside `dynamic.c`, the convention is to have a separate `impl.c` which implements all the functions (which can be shared with the C target wrapper), e.g. `mylib_impl_div` and call it inside `mylib_div`. 

### Breakdown

- `ARG_POP(_g, type)`: macro function to grab the last argument of the current Dither function. To grab all arguments, one must start from the last and end at the first. It discards the `var_t` container and returns the content.
  - `_g`: pass `_g` from the wrapper function argument
  - `type`: see appendix A, VM var_t field.
- `var_t* u = ARG_POP_VAR_NO_FREE(_g);`: similar to `ARG_POP` but does not discard the `var_t` container. Useful for polymorphic arguments.
  - `u->type->vart`. Check the type of the variable. see appendix A, ID.
  - `u->u.i32`. Grab the actual content yourself. For field name for each type, see appendix A, VM var_t field.
  - `free(u)`. required to discard the container later.
- `var_t* ret` passed as the first argument of the wrapper function, to hold the return value. Assign to `ret->u` (e.g. `ret->u.i32`) before returning. See see appendix A, VM var_t field.
- `gstate_t* g`: global state of the VM, passed as the second argument of the wrapper funciton.
- `gc_alloc_(_g, size)`: allocate (zeroed out) memory that will be managed by the garbage collector. Should be used for all Dither types allocated in the wrapper functions.
  
### Creating various composite type variables

Lists:

```c
lst_t* l = (lst_t*)gc_alloc_(_g,sizeof(lst_t));
l->n     = num_elements;
l->cap   = l->n;       // or bigger
l->w     = element_size_bytes;
l->data  = calloc(l->w,l->cap);
l->type  = ret->type;
```

Arrays:

```c
arr_t* a = (arr_t*)gc_alloc_(_g,sizeof(arr_t)+ndim*4);
a->ndim = ndim;
a->w = element_size_bytes;
a->n = num_elements;
a->dims[0] = h;
a->dims[1] = w;
// ... (repeat for ndim)
a->data = calloc(a->w,a->n);
a->type = ret->type;
```

Vectors:

```c
vec_t* v = (vec_t*)gc_alloc_(
  _g,
  sizeof(vec_t)+(num_elements*element_size_bytes)
);
v->n = num_elements;
v->w = element_size_bytes;
v->type = ret->type;
v->data[0] = x;
v->data[1] = y;
// ... (repeat for num_elements)
v->type = ret->type;
```

Strings:

```c
stn_t* s = (stn_t*)gc_alloc_(_g,sizeof(stn_t)+num_chars+1);
s->n = num_chars;
s->w = 1;
memcpy(s->data, c_str, num_chars);
s->type = ret->type;
```

Structs:

```c
obj_t* o = gc_alloc_(_g, sizeof(obj_t));
o->data = calloc(number_of_bytes_needed,1); // tightly packed, no C-like padding
((obj_t**)(o->data))[0] = o; // self
((some_type*)((o->data)+8))[0] = first_field;
((some_type*)((o->data)+8+some_offset))[0] = second_field;
// ... repeat for number of fields
o->type = ret->type;
```

Tuples:

```c
tup_t* tup = gc_alloc_(_g,sizeof(tup_t)+number_of_bytes_needed); // tightly packed, no C-like padding
((some_type*)(tup->data))[0] = first_item;
((some_type*)((tup->data)+some_offset))[0] = second_item;
// ... repeat for number of items
tup->type = ret->type;
```

Unions:

Unions have a field `var` which is a `var_t*`, where you simply assign the current value wrapped in a `var_t*` to

Example for composite type within composite type (`list[vec[f32,3]]`):

```c
lst_t* l = (lst_t*)gc_alloc_(_g,sizeof(lst_t));
l->n = n;
l->cap = n;
l->w = sizeof(vec_t**);
l->type = typ;
l->data = malloc(sizeof(vec_t**)*n);
for (int i = 0; i < n; i++){
  vec_t* v = (vec_t*)gc_alloc_(_g,sizeof(vec_t)+(d*sizeof(float)));
  v->n = d;
  v->w = sizeof(float);
  v->type = (type_t*)(l->type->u.elem.head->data);
  memcpy(v->data, data + (i*d), d*sizeof(float));
  ((vec_t**)(l->data))[i] = v;
}
```

How to obtain the `->type` field (`type_t*`) for created composite type variable:

- In the interpreter, all the `type_t*`s are created upon reading the bytecode, and variables simply keep (sometimes shared) pointers to them. No new ones are created during the execution of the program, and they never get freed until the interpreter exits.
- Simplest situation: the variable is the return variable. `v->type=ret->type`
- Also simple situation: the type is contained the type of the return variable. (e.g. to obtain `vec[f32,3]` from `list[vec[f32,3]]`: `v->type=ret->type->u.elem.head->data`, or `list[i32]` from `tup[i32,list[i32],f32]`: `v->type=ret->type->u.elem.head->next->data`).
- The variable shares the type with an argument, or is contained by the type of an argument: same as above.
- The variable type is not associated with any type in the arguments or the return variable (rare): allocate it yourself once in `lib_init_mylib`. If you don't feel like recursively constructing the `type_t` yourself, here's an easy cheat using the interpreter's parser for type from strings:
  
```c
type_t* type_arr_u8_1 = NULL;
// in lib_init_mylib:
char* bytes = "arr[u8,1]\n";
int n_bytes = strlen(bytes);
FILE* fp = fmemopen(bytes,n_bytes,"r");
type_arr_u8_1 = (type_t*)read_type(fp);
```

## C Target

Template (static.c):

```c
#ifndef MYLIB
#define MYLIB

void mylib__div(){
  int32_t __ARG(second);
  int32_t __ARG(first);
  int32_t answer = first/second;
  __put_ret(&answer);
}

#endif
```

The functions must be named as `{libraryname}__{funcname}`, with double underscore in-between. Otherwise, the whole file can just be a list of such function implementations.

Unlike `dynamic.c` which gets compiled to `dynamic.so` first, `static.c` simply get `#include`d into user's source code and get compiled together with it.

For polymorphic arguments whose type needs to be figured out:

```c
int t = __peek_arg_type();
int n = __peek_arg_size();
if (t == VART_F32){ // could be a f32, or vec[f32,n] depending on `n`
  float x[n];
  __pop_arg(x, n);
}else{
  // ...
}
```

### Creating various composite type variables

Lists:

```c
__list_t* l = __gc_alloc(VART_LST, sizeof(__list_t));
l->n = num_elements;
l->w = element_size_bytes;
l->t = type_id; // e.g. VART_F32, see Appendix A, ID. 
l->cap = num_elements; // or bigger
l->data = malloc(l->w*l->cap);
```

Arrays:

```c
__arr_t* a = __gc_alloc(VART_ARR, sizeof(__arr_t)+ndim*4);
a->ndim = ndim;
a->n = num_elements;
a->w = element_size_bytes;
a->t = type_id; // e.g. VART_F32, see Appendix A, ID. 
a->data = malloc(a->w*a->n);
a->dims[0] = h;
a->dims[1] = w;
// ... (repeat for ndim)
```

Vectors (just a C array but copied by value):

```c
some_type v[num_elements];
//then e.g. __put_ret(v); to give it back to runtime
```

Strings:

```c
int n = strlen(your_string);
char* s = __gc_alloc(VART_STR, n+1);
memcpy(s, your_string, n);
```

Structs:

Structs are slightly complicated because the info about which fields need to be garbage collected (i.e. anything allocated with `__gc_alloc`) is encoded in (header part of) the struct itself.

```c
void* o = __gc_alloc(VART_STT, number_of_bytes_needed); // tightly packed, no C-like padding
((int32_t*)o)[0] = number_of_GC_fields; // (not counting self)
((int32_t*)o)[1] = offset_of_first_GC_field;
((int32_t*)o)[2] = offset_of_second_GC_field;
// ... repeat for each garbage collected field
((void**)(o+some_offset))[0] = o; // self
((some_type*)(o+some_offset))[0] = some_value;
// ... repeat for all fields
```

For a `typedef P={x:i32,y:i32}` which doesn't involve GC fields this could be as simple as:

```c
void* o = __gc_alloc(VART_STT, 20);
void* oo = (char*)o+4; // skip over GC count, which is already zeroed out by __gc_alloc.
((void**)(oo))[0] = o; // self
((int32_t*)(oo))[2] = x;
((int32_t*)(oo))[3] = y;
```

Tuples:

Similar to structs, tuples also need a header, but the header records both the type and offset of all items in the tuple, with each entry being 5 bytes (type ID (char) + offset (int32)).

```c
char* tup = __gc_alloc(VART_TUP, number_of_bytes_needed); // tightly packed, no C-like padding
((char*)tup)[0]  = first_item_type_id; // e.g. VART_I32, see Appendix A, ID
((char*)tup)[5]  = second_item_type_id;
// ... repeat for each item
((char*)tup)[num_items * 4 + 1] = 0; // zero for end of enumeration

*(int32_t*)(tup+1)  = first_item_offset;
*(int32_t*)(tup+6)  = second_item_offset;
// ... repeat for each item
*(int32_t*)(tup+(num_items * 4 + 2)) = number_of_bytes_needed;

*(some_type*)(tup+first_item_offset) = first_item;
*(some_type*)(tup+second_item_offset) = second_item;
// ... repeat for each item
```

Unions:

Allocate with `__gc_alloc(VART_UON, sizeof(__union_t)) + biggest_data_size`
Then overwrite `->data` with current value. Set `->t` to current type ID,
`->w` to current value size, `->sel` to index of current value among all options.

## JavaScript Target

Template

```js
globalThis.$mylib = new function(){
  let that = this;

  that.div = function(retype){
    let [first,second] = $pop_args(2);
    return ~~(first/second);
  }
}
```

`$pop_args(n)` grabs last arguments by the correct order, so you don't have to write them in reverse. The function also unwraps the arguments, discarding the container which encodes the exact Dither type in them, and returns JavaScript native types. Alternatively, you can look at the `$args` global array directly, which retains all the info.

To return, you can either return a wrapped type, or a JS native type, and the caller will deal with it according to function signature. The exception is returning a container type that contains another container type, in which case the inner container type needs to be wrapped/tagged with type info.

### Creating various composite type variables

Lists:

```js
let l = [1,2,3];
l.__type = {con:'list',elt:'i32'}
```

Arrays:

```js
let a = [1,2,3];
a.__type = {con:'arr',elt:['i32',ndim]}
a.__dims = [h,w,/*...*/]
```

Vectors:

```js
let v = new Float32Array([1,2,3]);
v.__type = {con:'vec',elt:['i32',3]}
```

Strings:

```js
let s = "hello";
// or:
let s_wrapped = Object.assign(["hello"],{__type:'str'});
```

Structs:

```js
let o = {
  "field0":value0,
  "field1":value1,
}
```

Tuples:

```js
let tup = [1,"hello",2]
tup.__type = {con:'tup',elt:['i32','str','i32']}
```

Unions:

A JS object with keys:
- `__val` current value
- `__sel` index of the current value among all options
- `__type` {con:'union',elt:[...]}

## Wrapping callbacks

It is possible, but not at all convenient (since it involves calling Dither code in target language!), and not very well tested. Nevertheless, here's some example code (used for wrapping ODE's nearCallback):

dynamic.c:

```c
#define MAX_CB_ADDRS 256
fun_t cb_addrs[MAX_CB_ADDRS];
int n_cb_addrs = 0;

void cb_dNearCallback(void *data, dGeomID o1, dGeomID o2){
  fun_t f = cb_addrs[n_cb_addrs-1];

  var_t* v0 = var_new(type_u64); //type_u64 obtained from read_type trick, see above
  v0->u.u64 = (uintptr_t)data;
  ARR_PUSH(uintptr_t, _G->args, v0);

  var_t* v1 = var_new(type_u64);
  v1->u.u64 = (uintptr_t)o1;
  ARR_PUSH(uintptr_t, _G->args, v1);

  var_t* v2 = var_new(type_u64);
  v2->u.u64 = (uintptr_t)o2;
  ARR_PUSH(uintptr_t, _G->args, v2);

  map_t* r_frame = (map_t*)(_G->vars.tail->data);
  map_t* frame = frame_start();

  int nret = _G->ret_pts.len;
  list_node_t* q = f.captr.head;
  while (q){
    pair_t* kv = (pair_t*)(q->data);
    var_t* v = (var_t*)(kv->val);
    var_t* u = var_new(v->type);
    u->u = v->u;
    str_t t;
    t.len = strlen(kv->key);
    t.data = kv->key;
    free(map_overwrite(frame, &t, u));
    q = q->next;
  }
  list_node_t* ins_node = f.ptr;
  while (1){
    instr_t* ins = (instr_t*)((ins_node)->data);
    if (INSIS3("ret") && nret == _G->ret_pts.len){
      do{
        frame = frame_end();
      }while(frame != r_frame);
      break;
    }
    ins_node = execute_instr(ins_node);
  }
}
EXPORTED void ode_SpaceCollide(var_t* ret, gstate_t* _g){
  fun_t* fun_callback = ARG_POP(_g,fun);
  cb_addrs[n_cb_addrs++] = *fun_callback;
  dNearCallback* callback = cb_dNearCallback;
  void* data = (void*)ARG_POP(_g,u64);
  dSpaceID space = (dSpaceID)ARG_POP(_g,u64);
  dSpaceCollide(space,data,callback);
  n_cb_addrs-=1;
}
```

static.c:

```c
#define MAX_CB_ADDRS 256
__func_t cb_addrs[MAX_CB_ADDRS];
int n_cb_addrs = 0;

void cb_dNearCallback(void *data, dGeomID o1, dGeomID o2){
  __func_t f = cb_addrs[n_cb_addrs-1];

  __push_arg(&data,VART_U64,8);
  __push_arg(&o1,VART_U64,8);
  __push_arg(&o2,VART_U64,8);

  void* tmp = malloc(f.siz);
  memcpy(tmp,f.captr,f.siz);
  char* top = (char*)tmp + f.siz;
  while (top > (char*)tmp){
    char vt = *((char*)(top-=1));
    int sz;
    memcpy(&sz, (top-=4), 4);
    void* ptr = (top-=sz);
    __push_arg(&ptr,vt,8);
  }
  int v = 0;
  __push_retpt(&v, VART_NUL, 4);
  f.funptr();
  __POP_RETPT;
  memcpy(&v, __retpts[__retpts_idx].var, 4);
  free(tmp);
}

void ode__SpaceCollide(){
  __func_t* __ARG(fun_callback);
  cb_addrs[n_cb_addrs++] = *fun_callback;
  dNearCallback* callback = cb_dNearCallback;
  void* __ARG(data);
  dSpaceID __ARG(space);
  dSpaceCollide(space,data,callback);
  n_cb_addrs-=1;
}
```

static.js:

```js
that.SpaceCollide = async function(retype){
  if (!wrap) wrap = await ODEWRAP();
  let [space,data,callback] = $pop_args(3);
  space = Number(space);
  data = Number(data);
  let collect_callback = [];
  function fun_callback(a0,a1,a2){
    collect_callback.push([a0,a1,a2]);
  }
  let bak_callback = callback;
  callback = wrap.addFunction(fun_callback,'viii');
  let ret = wrap._dSpaceCollide(space,data,callback);
  let out = ret;
  for (let i = 0; i < collect_callback.length; i++){
    let aa = collect_callback[i];
    aa = aa.map(a=>Object.assign(new $typed_cons.u64([a]),{__type:'u64'}));
    $args.push(...aa);
    $args.push(...bak_callback.__captr.map($value));
    await bak_callback.__funptr();
  }
  return out;
}
```


## Appendix A: Correspondence between types in Dither and types in C

| Dither type | ID | VM impl. | VM var_t field | C impl.| Description |
|--|---|---|---|---|---|
| u8    | VART_U08 | uint8_t  | u8  | uint8_t    | |
| i8    | VART_I08 | int8_t   | i8  | int8_t     | |
| u16   | VART_U16 | uint16_t | u16 | uint16_t   | |
| i16   | VART_I16 | int16_t  | i16 | int16_t    | |
| u32   | VART_U32 | uint32_t | u32 | uint32_t   | |
| i32   | VART_I32 | int32_t  | i32 | int32_t    | |
| u64   | VART_U64 | uint64_t | u64 | uint64_t   | |
| i64   | VART_I64 | int64_t  | i64 | int64_t    | |
| f32   | VART_F32 | float    | f32 | float      | |
| f64   | VART_F64 | double   | f64 | double     | |
| str   | VART_STR | stn_t*   | str | char*      | |
|       | VART_STT | obj_t*   | obj | char*      | |
| vec   | VART_VEC | vec_t*   | vec | dtype[n]   | Primitive type for homogeneous, multidimensional, immutable collection of numbers |
| tup   | VART_TUP | tup_t*   | tup | char*      | |
| arr   | VART_ARR | arr_t*   | arr | __arr_t*   | Multidimensional homogeneous fixed-size mutable array |
| list  | VART_LST | lst_t*   | lst | __list_t*  | Ordered, variable-size collection of homogeneous items |
| dict  | VART_DIC | dic_t*   | dic | __dict_t*  | Mutable homogeneous collection of key-value pairs. Keys and values can be of any type, but keys are usually of immutable types. |
| func  | VART_FUN | fun_t*   | fun | __func_t*  | |
| union | VART_UON | uon_t*   | uon | __union_t* | |
